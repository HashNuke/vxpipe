"""Negotiated G.722 and PCMU audio, using libsrtp and aiortc codecs."""

import asyncio
import secrets
import socket
from collections import deque
from fractions import Fraction

import av
import pylibsrtp
from aiortc.codecs.g711 import PcmuDecoder, PcmuEncoder
from aiortc.codecs.g722 import G722Decoder, G722Encoder
from aiortc.jitterbuffer import JitterFrame
from aiortc.rtcrtpreceiver import StreamStatistics
from aiortc.rtp import RtcpReceiverInfo, RtcpRrPacket, RtpPacket
from aiortc.utils import uint16_gt

from .media import tick
from .network import Link
from .recovery import bridge
from .sip_sdp import (
    negotiate,
    offer,
)


def clock():
    return asyncio.get_running_loop().time()


def bind_pair(ip):
    for _ in range(32):
        port = 30000 + 2 * secrets.randbelow(10000)
        audio = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        control = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        try:
            audio.bind((ip, port))
            control.bind((ip, port + 1))
            audio.setblocking(False)
            control.setblocking(False)
            return audio, control
        except OSError:
            audio.close()
            control.close()
    raise OSError("no local media pair available")


class PlayoutDecoder:
    def __init__(self):
        self.pcmu = PcmuDecoder()
        self.g722 = None
        self.pt = 0

    def frame(self, packet, index):
        if packet is not None:
            self.pt, data = packet
        if self.pt == 0:
            return self.pcmu.decode(
                JitterFrame(data if packet else bytes([255]) * 160, index)
            )[0]
        if packet is not None:
            if self.g722 is None:
                self.g722 = G722Decoder()
            return self.g722.decode(JitterFrame(data, index))[0]
        frame = av.AudioFrame(format="s16", layout="mono", samples=320)
        for plane in frame.planes:
            plane.update(bytes(plane.buffer_size))
        frame.sample_rate = 16000
        frame.time_base = Fraction(1, 16000)
        frame.pts = 2 * index
        return frame


class Media:
    def __init__(self, owner):
        self.owner = owner
        spec = getattr(owner, "network", None)
        self.links = {
            lane: Link(spec, lane)
            for lane in ("caller", "reply")
            if spec and spec.direction in (lane, "both")
        }
        self.key = secrets.token_bytes(30)
        self.ssrc = secrets.randbits(32)
        self.audio, self.control = bind_pair(owner.cfg.bind)
        self.stats = StreamStatistics(8000)
        self.packets = {}
        self.conceal = getattr(owner.cfg, "conceal", False)
        self.positions = {}
        self.non_voice = deque(maxlen=12)
        self.previous = None
        self.concealed = 0
        self.adaptive = getattr(owner.cfg, "adaptive", False)
        self.startup_extra_ms = 0
        self.restart_extra_ms = 0
        self.restart_floor = None
        self.deferred = 0.0
        self.first = asyncio.Event()
        self.remote_ssrc = None
        self.telephone_events = False
        self.speech = (0,)
        self.event = 101
        self.payload_types = {}
        self._accept_tick = None
        self.next = None
        self.empty_ticks = 0
        self.empty_slots = self.missed = self.late = self.resyncs = self.discarded = 0
        self.max_late_ms = 0.0
        self.max_depth = self.listener_high_water = self.listener_discarded = 0
        self.reordered = 0
        self.transit = None
        self.jitter = 0.0

    def playback_report(self):
        return {
            "startup_extra_ms": self.startup_extra_ms,
            "restart_extra_ms": self.restart_extra_ms,
            "adaptive": self.adaptive,
            "conceal": self.conceal,
            "concealed_ms": 20 * self.concealed,
            "empty_ms": 20 * self.empty_slots,
            "late": self.late,
            "overflow_discarded": self.discarded,
            "resyncs": self.resyncs,
            "buffer_high_water": self.max_depth,
            "listener_discarded": self.listener_discarded,
            "listener_high_water": self.listener_high_water,
            "missed_deadlines": self.missed,
            "max_late_ms": round(self.max_late_ms, 2),
            "reordered": self.reordered,
            "jitter_ms": round(self.jitter / 8, 3)
            if self.transit is not None and self.owner.received > 1
            else None,
            "rtp_lost": self.stats.packets_lost
            if self.stats.packets_received
            else None,
        }

    def offer(self):
        return offer(
            self.owner.cfg.bind,
            self.audio.getsockname()[1],
            self.key,
            self.owner.cfg.codec,
        )

    def start(self, answer, *, incoming=False):
        cfg = self.owner.cfg
        agreement = negotiate(cfg, answer, incoming=incoming)
        port, remote_key = agreement.port, agreement.key
        self.speech = agreement.speech
        self.event = agreement.event
        self.telephone_events = self.event is not None
        self.conceal = self.conceal and self.speech == (0,)
        self.audio.connect((cfg.ip, port))
        self.control.connect((cfg.ip, port + 1))
        self.sender = pylibsrtp.Session(
            pylibsrtp.Policy(self.key, pylibsrtp.Policy.SSRC_SPECIFIC, self.ssrc)
        )
        self.receiver = pylibsrtp.Session(
            pylibsrtp.Policy(remote_key, pylibsrtp.Policy.SSRC_ANY_INBOUND)
        )

    def accept_transfer(self):
        if not self.telephone_events or self._accept_tick is not None:
            raise ValueError("private keypad acceptance unavailable")
        self._accept_tick = 0

    def outgoing(self, sequence, timestamp, marker, payload):
        # RFC 4733 shares the audio sequence and clock. Repeat the final
        # event twice for loss recovery, keeping its onset and duration.
        step = self._accept_tick
        kind = self.speech[0]
        if step is not None and step <= 8:
            self._accept_tick += 1
            if step == 8:
                marker = 1
            else:
                kind = self.event
                marker = int(step == 0)
                timestamp -= 160 * step
                duration = min(step + 1, 6) * 160
                payload = bytes(
                    [1, 10 | (128 if step >= 5 else 0)]
                ) + duration.to_bytes(2, "big")
        return RtpPacket(
            kind, marker, sequence & 0xFFFF, timestamp & 0xFFFFFFFF, self.ssrc, payload
        )

    async def send(self):
        encoder = G722Encoder() if self.speech[0] == 9 else PcmuEncoder()
        sequence = secrets.randbits(16)
        timestamp = secrets.randbits(32)
        marker = 1
        while True:
            frame = await self.owner.mic.recv()
            # Keypad packets consume RTP slots but carry no speech. Advancing
            # the G.722 predictor here would desynchronize the remote decoder.
            if self._accept_tick is not None and self._accept_tick < 8:
                frames = [b""]
            else:
                frames, _ = encoder.encode(frame)
            for payload in frames:
                packet = self.outgoing(sequence, timestamp, marker, payload)
                wire = self.sender.protect(packet.serialize())
                if link := self.links.get("caller"):
                    link.submit(wire)
                else:
                    await asyncio.get_running_loop().sock_sendall(self.audio, wire)
                marker = 0
                sequence = (sequence + 1) & 0xFFFF
                timestamp = (timestamp + 160) & 0xFFFFFFFF

    async def transmit(self):
        loop = asyncio.get_running_loop()
        while True:
            await loop.sock_sendall(self.audio, await self.links["caller"].receive())

    async def collect(self):
        loop = asyncio.get_running_loop()
        while True:
            self.links["reply"].submit(await loop.sock_recv(self.audio, 2048))

    async def receive(self):
        decoder = PlayoutDecoder()
        while True:
            if link := self.links.get("reply"):
                data = await link.receive()
            else:
                data = await asyncio.get_running_loop().sock_recv(self.audio, 2048)
            try:
                packet = RtpPacket.parse(self.receiver.unprotect(data))
            except (pylibsrtp.Error, ValueError):
                self.owner.drops += 1
                continue
            if self.remote_ssrc is None:
                self.remote_ssrc = packet.ssrc
            if packet.ssrc != self.remote_ssrc:
                self.owner.drops += 1
                continue
            previous = self.stats.max_seq
            self.stats.add(packet)
            if previous is not None and uint16_gt(previous, packet.sequence_number):
                self.reordered += 1
            if packet.payload_type not in self.speech or len(packet.payload) != 160:
                self.non_voice.append(packet.sequence_number)
                continue
            self.owner.received += 1
            # Signed modular transit deltas in the 8 kHz RTP clock (RFC 3550).
            transit = round(clock() * 8000) - packet.timestamp
            if self.transit is not None:
                delta = (transit - self.transit + 2**31) % 2**32 - 2**31
                self.jitter += (abs(delta) - self.jitter) / 16
            self.transit = transit
            if tap := getattr(self.owner, "tap", None):
                frame = decoder.frame(
                    (packet.payload_type, packet.payload), packet.timestamp
                )
                tap("sip_received", frame.to_ndarray().tobytes(), frame.sample_rate)
            if self.next is None:
                self.next = packet.timestamp
                self.first.set()
            elif self.empty_ticks >= 3 and not self.packets:
                # A PBX can pause its RTP clock during silence while listener
                # playout keeps ticking. Refill the 40 ms jitter cushion only
                # from a new sequence position, never a delayed old packet.
                if not uint16_gt(packet.sequence_number, previous):
                    self.late += 1
                    self.owner.drops += 1
                    continue
                self.deferred = 0.0
                self.resyncs += 1
                # Rewinding the playout cursor must not reopen pre-pause slots.
                # A marked first packet also rules out earlier talkspurt audio.
                self.restart_floor = (
                    (packet.sequence_number - 1) & 0xFFFF if packet.marker else previous
                )
                self.next = (packet.timestamp - 2 * 160) & 0xFFFFFFFF
                self.empty_ticks = 0
            if self.restart_floor is not None and not uint16_gt(
                packet.sequence_number, self.restart_floor
            ):
                self.late += 1
                self.owner.drops += 1
                continue
            delta = (packet.timestamp - self.next) & 0xFFFFFFFF
            if delta >= 0x80000000:
                self.late += 1
                self.owner.drops += 1
                continue
            if delta >= 160 * 12 or delta % 160:
                self.deferred = 0.0
                self.restart_floor = None
                self.discarded += len(self.packets)
                self.owner.drops += len(self.packets)
                self.packets.clear()
                self.payload_types.clear()
                self.positions.clear()
                self.previous = None
                self.next = packet.timestamp
                self.owner.emit("receiver_overflow", self.owner.drops)
            if self.conceal:
                self.positions[packet.timestamp] = (
                    packet.sequence_number,
                    packet.marker,
                )
            self.payload_types[packet.timestamp] = packet.payload_type
            self.packets[packet.timestamp] = packet.payload
            self.max_depth = max(self.max_depth, len(self.packets))

    async def reports(self):
        await self.first.wait()
        stats = self.stats
        while True:
            await asyncio.sleep(2)
            report = RtcpReceiverInfo(
                self.remote_ssrc,
                stats.fraction_lost,
                stats.packets_lost,
                stats.cycles + stats.max_seq,
                stats.jitter,
                0,
                0,
            )
            data = self.sender.protect_rtcp(bytes(RtcpRrPacket(self.ssrc, [report])))
            await asyncio.get_running_loop().sock_sendall(self.control, data)

    def recover(self, frame, position):
        previous, self.previous = self.previous, None
        if position is not None:
            self.previous = (position[0], frame.to_ndarray().ravel())
            return frame
        if previous is None or self.next not in self.positions:
            return frame
        seq, marker = self.positions[self.next]
        if (
            marker
            or (seq - previous[0]) % 65536 != 2
            or (seq - 1) % 65536 in self.non_voice
        ):
            return frame
        following = PcmuDecoder().decode(JitterFrame(self.packets[self.next], 0))[0]
        pcm = bridge(previous[1], following.to_ndarray().ravel())
        if pcm is None:
            return frame
        replacement = av.AudioFrame.from_ndarray(
            pcm[None, :], format="s16", layout="mono"
        )
        replacement.sample_rate = frame.sample_rate
        replacement.pts = frame.pts
        replacement.time_base = frame.time_base
        self.concealed += 1
        return replacement

    async def playout(self):
        decoder = PlayoutDecoder()
        resampler = av.AudioResampler(
            format="s16", layout="mono", rate=16000, frame_size=320
        )
        await self.first.wait()
        deadline = clock() + 0.04
        rate = 8000
        index = 0
        while True:
            due = deadline
            deadline = await tick(deadline)
            late_ms = round((clock() - due) * 1_000_000_000) / 1_000_000
            self.max_late_ms = max(self.max_late_ms, late_ms)
            if late_ms >= 20:
                self.missed += 1
            if (
                self.adaptive
                and index == 0
                and not self.startup_extra_ms
                and late_ms < 20
                and len(self.packets) == 1
            ):
                # One startup extension only. Never stall an active turn.
                self.startup_extra_ms = 20
                continue
            if self.adaptive:
                # After an event loop stall, retire excess delay gradually.
                # Preserve the initial cushion and avoid back-to-back output.
                earliest = due + late_ms / 1000 + 0.015
                target = due + 0.020
                if earliest > target:
                    self.deferred = min(0.24, self.deferred + earliest - target)
                    deadline = earliest
                elif self.deferred and len(self.packets) >= 3:
                    advance = min(self.deferred, target - earliest, 0.005)
                    deadline = target - advance
                    self.deferred -= advance
            # Keep the silence clock running while a thin restart fills. Never
            # pause again once the first packet of this talkspurt has played.
            if self.restart_floor is not None and self.next in self.packets:
                self.restart_floor = None
                if self.adaptive and len(self.packets) == 1 and late_ms < 20:
                    self.restart_extra_ms += 20
                    self.next = (self.next - 160) & 0xFFFFFFFF
            position = self.positions.pop(self.next, None)
            data = self.packets.pop(self.next, None)
            if data is None and not self.packets and self.empty_ticks >= 2:
                self.deferred = 0.0
            self.next = (self.next + 160) & 0xFFFFFFFF
            if data is None:
                self.empty_slots += 1
                self.empty_ticks += 1
                self.owner.emit("listener_gap", 20)
            else:
                self.empty_ticks = 0
                self.owner.played += 1
            pt = self.payload_types.pop((self.next - 160) & 0xFFFFFFFF, self.speech[0])
            frame = decoder.frame((pt, data) if data else None, index)
            if frame.sample_rate != rate:
                rate = frame.sample_rate
                resampler = av.AudioResampler(
                    format="s16", layout="mono", rate=16000, frame_size=320
                )
            if tap := getattr(self.owner, "tap", None):
                tap("sip_buffered", frame.to_ndarray().tobytes(), frame.sample_rate)
            if self.conceal:
                frame = self.recover(frame, position)
            for mono in resampler.resample(frame):
                if self.owner.output.full():
                    self.listener_discarded += 1
                    self.owner.output.get_nowait()
                    self.owner.emit("listener_gap", 20)
                self.owner.output.put_nowait(mono.to_ndarray().tobytes())
                self.listener_high_water = max(
                    self.listener_high_water, self.owner.output.qsize()
                )
            index += 160

    def close(self):
        self.previous = None
        self.positions.clear()
        self.packets.clear()
        for link in self.links.values():
            link.close()
        self.audio.close()
        self.control.close()
