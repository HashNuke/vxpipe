"""One independent Opus peer. The listener consumes samples on a 20 ms clock."""

import asyncio
import json
from fractions import Fraction

import av
from aiortc import (
    AudioStreamTrack,
    RTCConfiguration,
    RTCPeerConnection,
    RTCRtpSender,
    RTCSessionDescription,
)
from aiortc.mediastreams import MediaStreamError


async def tick(deadline):
    loop = asyncio.get_running_loop()
    await asyncio.sleep(max(0, deadline - loop.time()))
    return max(deadline + 0.02, loop.time())


class Microphone(AudioStreamTrack):
    def __init__(self, emit):
        super().__init__()
        self.notify = emit
        self.tap = None
        self.deadline = 0
        self.pts = 0
        self.pcm = b""
        self.uid = None

    def put(self, uid, pcm):
        if self.pcm or not pcm or len(pcm) % 2 or len(pcm) > 48000 * 2 * 20:
            raise ValueError("invalid or overlapping microphone input")
        self.pcm = memoryview(pcm)
        self.uid = uid
        self.started = False

    async def recv(self):
        if self.readyState != "live":
            raise MediaStreamError
        self.deadline = await tick(self.deadline or asyncio.get_running_loop().time())
        data = bytes(self.pcm[:1920])
        if data:
            if not self.started:
                self.notify("speech_started", self.uid)
                self.started = True
            self.pcm = self.pcm[len(data) :]
            if not self.pcm:
                self.notify("speech_finished", self.uid)
        if self.tap:
            self.tap("sent", data.ljust(1920, b"\0"), 48000)
        frame = av.AudioFrame(format="s16", layout="mono", samples=960)
        frame.planes[0].update(data.ljust(1920, b"\0"))
        frame.sample_rate = 48000
        frame.time_base = Fraction(1, 48000)
        frame.pts = self.pts
        self.pts += 960
        return frame


class Peer:
    def __init__(self, listener, emit):
        self.emit = emit
        self.listener = listener
        self.mic = Microphone(emit)
        self.pc = RTCPeerConnection(RTCConfiguration(iceServers=[]))
        self.frames = asyncio.Queue(12)
        self.output = asyncio.Queue(50)
        self.tasks = []
        self.ready = asyncio.Event()
        self.closed = False
        self.received = 0
        self.drops = 0
        self.played = 0

    async def connect(self, offer):
        self.pc.addTrack(self.mic)
        codecs = RTCRtpSender.getCapabilities("audio").codecs
        self.pc.getTransceivers()[0].setCodecPreferences(
            [c for c in codecs if c.mimeType.lower() == "audio/opus"]
        )
        chat = self.pc.createDataChannel("chat", ordered=True)

        @chat.on("open")
        def ready():
            chat.send(
                json.dumps(
                    {
                        "id": "probe",
                        "label": "rtvi-ai",
                        "type": "client-ready",
                        "data": {
                            "version": "2.1.0",
                            "about": {"library": "call-probe"},
                        },
                    }
                )
            )

        @chat.on("message")
        def message(data):
            try:
                event = json.loads(data)
            except (ValueError, TypeError):
                return
            if not isinstance(event, dict) or event.get("label") != "rtvi-ai":
                return
            kind = event.get("type")
            if kind == "bot-ready":
                self.ready.set()
            if kind in (
                "bot-ready",
                "bot-started-speaking",
                "bot-stopped-speaking",
                "user-started-speaking",
                "user-stopped-speaking",
                "user-transcription",
                "bot-output",
            ):
                self.emit("rtvi", kind)

        @self.pc.on("track")
        def track(remote):
            if remote.kind == "audio" and not self.tasks:
                self.tasks = [
                    asyncio.create_task(fn)
                    for fn in (self.decode(remote), self.playout(), self.listen())
                ]

                for task in self.tasks:
                    task.add_done_callback(self.completed)

        @self.pc.on("connectionstatechange")
        def changed():
            self.emit("peer", self.pc.connectionState)

        async with asyncio.timeout(18):
            await self.pc.setLocalDescription(await self.pc.createOffer())
            response = await offer(
                {
                    "sdp": self.pc.localDescription.sdp,
                    "type": "offer",
                    "pc_id": None,
                    "restart_pc": False,
                }
            )
            await self.pc.setRemoteDescription(
                RTCSessionDescription(response["sdp"], "answer")
            )
            await self.ready.wait()

    def completed(self, task):
        if not task.cancelled() and task.exception() is not None and not self.closed:
            self.emit("media_error", None)

    async def decode(self, remote):
        resample = av.AudioResampler(
            format="s16", layout="mono", rate=16000, frame_size=320
        )
        try:
            while True:
                frame = await remote.recv()
                for mono in resample.resample(frame):
                    self.received += 1
                    if self.frames.full():
                        self.frames.get_nowait()
                        self.drops += 1
                        self.emit("receiver_overflow", self.drops)
                    self.frames.put_nowait(mono.to_ndarray().tobytes())
        except MediaStreamError:
            self.emit("track_ended", None)

    async def playout(self):
        frame = await self.frames.get()
        deadline = asyncio.get_running_loop().time() + 0.04
        while True:
            deadline = await tick(deadline)
            if frame is not None:
                self.played += 1
            else:
                self.emit("listener_gap", 20)
            if self.output.full():
                self.output.get_nowait()
                self.emit("listener_gap", 20)
            self.output.put_nowait(frame or bytes(640))
            frame = self.frames.get_nowait() if not self.frames.empty() else None

    async def listen(self):
        while True:
            await self.listener(await self.output.get())

    async def inbound_stats(self):
        # aiortc 1.17.2 reports jitter in seconds per inbound RTP stream.
        try:
            async with asyncio.timeout(0.5):
                stats = await self.pc.getStats()
            return [
                {
                    "received": row.packetsReceived,
                    "lost": row.packetsLost,
                    "jitter_ms": row.jitter * 1000,
                }
                for row in stats.values()
                if row.type == "inbound-rtp" and row.kind == "audio"
            ] or None
        except Exception:  # noqa: BLE001 - optional telemetry must not break audio reports
            return None

    async def close(self):
        self.closed = True
        self.mic.stop()
        for task in self.tasks:
            task.cancel()
        await asyncio.gather(*self.tasks, return_exceptions=True)
        await self.pc.close()
