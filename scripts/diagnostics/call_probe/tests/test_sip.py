import asyncio
import base64
from dataclasses import replace

import numpy as np
import pytest

from call_probe.sip import SipConfig, SipPeer
from call_probe.sip_sdp import parse_answer
from call_probe.sip_signaling import response

HOST = "pbx.example.test"
BIND = "172.20.0.1"
IP = "172.20.0.2"
KEY = bytes(range(30))


def fixture():
    return SipConfig(HOST, 5061, IP, BIND, "/test/ca", "1001", "/test/secret", "2001")


def test_only_the_approved_private_tls_route_is_dialable():
    cfg = fixture()
    assert "secret" not in repr(cfg)
    for field, value in [
        ("server", IP),
        ("server", "pbx.test\r\nOther: test"),
        ("username", "other@test"),
        ("extension", "+15551230000"),
        ("ip", "198.51.100.1"),
        ("ip", "169.254.169.254"),
        ("ip", "127.0.0.1"),
        ("bind", "0.0.0.0"),
        ("port", 0),
    ]:
        with pytest.raises(ValueError):
            replace(cfg, **{field: value})


async def test_a_grant_for_another_extension_fails_before_network_io(monkeypatch):
    async def mismatch(_):
        return {"sip_nonce": "a" * 32, "sip_extension": "1002"}

    def network(_):
        pytest.fail("unapproved call reached media startup")

    monkeypatch.setattr("call_probe.sip.Media", network)
    caller = SipPeer(None, lambda *_: None, fixture())
    with pytest.raises(ValueError, match="grant"):
        await caller.connect(mismatch)


async def test_a_missing_or_malformed_grant_cannot_fall_back_to_an_ordinary_call():
    async def invalid(payload):
        assert payload == {"type": "sip"}
        return {"sip_extension": "2001", "sip_nonce": "injected\r\nVia: value"}

    for offer in [None, invalid]:
        caller = SipPeer(None, lambda *_: None, fixture())
        with pytest.raises(ValueError, match="grant"):
            await caller.connect(offer)
        await caller.close()
        await caller.close()


def test_only_an_encrypted_pcmu_answer_from_the_pinned_peer_is_accepted():
    crypto = base64.b64encode(KEY).decode()
    sdp = (
        f"v=0\r\nc=IN IP4 {IP}\r\nt=0 0\r\nm=audio 18002 RTP/SAVP 0\r\n"
        f"a=crypto:1 AES_CM_128_HMAC_SHA1_80 inline:{crypto}\r\n"
        "a=rtpmap:0 PCMU/8000\r\na=ptime:20\r\na=sendrecv\r\n"
    )
    assert parse_answer(fixture(), sdp) == (18002, KEY)
    for original, wrong in [
        (IP, "10.0.0.9"),
        ("18002", "17892"),
        ("18002", "18100"),
        ("SAVP", "AVP"),
        ("PCMU", "PCMA"),
        ("20\r\na=sendrecv", "30\r\na=recvonly"),
        ("crypto:1", "crypto:2"),
        ("inline:", "plaintext:"),
        ("sendrecv", "rtcp:19001"),
        ("sendrecv", "sendrecv\r\nm=video 18004 RTP/SAVP 100"),
    ]:
        with pytest.raises(ValueError, match="answer"):
            parse_answer(fixture(), sdp.replace(original, wrong))


async def test_tls_keepalive_does_not_end_an_active_call():
    class Writer:
        def __init__(self):
            self.output = []

        def write(self, data):
            self.output.append(data)

        async def drain(self):
            pass

    reader = asyncio.StreamReader()
    writer = Writer()
    reader.feed_data(
        b"\r\n\r\n\r\nSIP/2.0 200 OK\r\nCall-ID: local\r\nContent-Length: 0\r\n\r\n"
    )
    reader.feed_eof()
    result = await response(reader, writer)
    assert result.status == 200
    assert writer.output == [b"\r\n"]


async def test_ambiguous_sip_framing_is_rejected_without_exposing_wire_data():
    for malformed in (
        b"Content-Length: 0\r\nContent-Length: 0",
        b"Content-Length: 65536",
    ):
        reader = asyncio.StreamReader()
        reader.feed_data(
            b"SIP/2.0 200 OK\r\nCall-ID: secret\r\n" + malformed + b"\r\n\r\n"
        )
        reader.feed_eof()
        with pytest.raises(ValueError) as error:
            await response(reader)
        assert "secret" not in str(error.value)


@pytest.mark.skipif(
    not __import__("os").environ.get("VXPIPE_PRIVATE_ECHO"),
    reason="isolated Asterisk echo fixture only",
)
@pytest.mark.parametrize("impaired", [False, True])
async def test_real_private_echo_receives_playable_pcm_and_hangs_up(impaired):
    import os
    from pathlib import Path

    root = Path(os.environ["VXPIPE_PRIVATE_ECHO"])
    cfg = SipConfig(
        "pbx.vxpipe.test",
        5061,
        IP,
        BIND,
        root / "ca.crt",
        "1001",
        root / "1001.password",
        "600",
        codec=os.environ.get("VXPIPE_PRIVATE_CODEC", "pcmu"),
    )
    heard = asyncio.Event()
    events = []
    samples = []

    async def playback(pcm):
        samples.append(pcm)
        if len(samples) >= 115 and np.max(np.frombuffer(pcm, "<i2")) > 500:
            heard.set()

    caller = SipPeer(playback, lambda *args: events.append(args), cfg)
    if impaired:
        from call_probe.network import Impairment

        caller.network = Impairment(delay_ms=(15, 35), loss="burst", seed=27)
    tapped = []
    caller.tap = lambda stage, pcm, rate: tapped.append((stage, len(pcm), rate))
    try:
        async with asyncio.timeout(12):
            await caller.connect(None)
            step = 2 * np.pi * 5000 / 48000 if cfg.codec == "g722" else 0.06
            voice = (np.sin(np.arange(144000) * step) * 12000).astype("<i2").tobytes()
            caller.mic.put("echo", voice)
            await heard.wait()
            assert caller.received >= 100
            if impaired:
                for lane in ("caller", "reply"):
                    stats = caller.media.links[lane].report()
                    assert stats["delivered"] >= 100 and stats["mean_delay_ms"] >= 14
            if cfg.codec == "g722":
                assert ("sip_received", 640, 16000) in tapped
                assert caller.media.speech == (9,)
                signal = np.frombuffer(b"".join(samples[-50:]), "<i2")
                power = np.abs(np.fft.rfft(signal))
                assert power[5000] > 10 * power[3000]
            else:
                assert ("sip_received", 320, 8000) in tapped
            assert ("peer", "failed") not in events
            assert all(len(chunk) == 640 for chunk in samples)
    finally:
        await caller.close()
    assert caller.ended
    assert ("speech_started", "echo") in events


@pytest.mark.parametrize(
    "adaptive, thin_restart",
    [(False, False), (False, True), (True, False), (True, True)],
)
@pytest.mark.parametrize("advance", [0, 170 * 160, 170 * 160 + 51])
async def test_playout_recovers_after_a_silent_pbx_without_replaying_old_packets(
    monkeypatch, advance, adaptive, thin_restart
):
    """Drive the listener clock independently of the PBX's RTP clock."""
    from types import SimpleNamespace

    from aiortc.rtp import RtpPacket

    from call_probe import sip_media

    monkeypatch.setattr(sip_media, "bind_pair", lambda _: (None, None))
    caller = SipPeer(None, lambda *_: None, fixture())
    media = sip_media.Media(caller)
    media.adaptive = adaptive
    media.receiver = SimpleNamespace(unprotect=lambda wire: wire)
    wire = asyncio.Queue()
    ready = asyncio.Event()
    start = (1 << 32) - 195 * 160

    async def read(_socket, _size):
        ready.set()
        return await wire.get()

    async def deliver(index, offset=0):
        await ready.wait()
        ready.clear()
        packet = RtpPacket(
            sequence_number=(65341 + index) & 0xFFFF,
            timestamp=(start + index * 160 + offset) & 0xFFFFFFFF,
            payload=b"\x80" * 160,
        )
        wire.put_nowait(packet.serialize())
        await ready.wait()

    samples = []
    clock = iter(range(195 + 170 + 372 + 5))

    async def tick(deadline):
        frame = next(clock, None)
        if frame is None:
            raise StopAsyncIteration
        if not caller.output.empty():
            pcm = caller.output.get_nowait()
            if frame == 500:
                samples.append(pcm)
        if 0 < frame < 195 and frame != 193:
            await deliver(frame)
        if frame == 363:
            # A pre-pause packet must not be used to restart the clock.
            await deliver(190)
        if frame == 365:
            await deliver(195, advance)
            # Never previously delivered, and now inside the refill window.
            await deliver(193)
        # One packet at restart, then a gap longer than the fixed cushion.
        # Remaining packets arrive at a steady cadence.
        delay = 3 if thin_restart else 0
        if 366 + delay <= frame < 365 + 372 + delay:
            await deliver(frame - 170 - delay, advance)
        return deadline + 0.02

    monkeypatch.setattr(asyncio.get_running_loop(), "sock_recv", read)
    monkeypatch.setattr(sip_media, "tick", tick)
    receiver = asyncio.create_task(media.receive())
    try:
        async with asyncio.timeout(3):
            await deliver(0)
            with pytest.raises(StopAsyncIteration):
                await media.playout()
        missed_restart = thin_restart and not adaptive
        assert caller.played == 194 + 372 - (2 if missed_restart else 0)
        assert caller.drops == 2 + (2 if missed_restart else 0)
        assert caller.received == caller.played + caller.drops
        stats = media.playback_report()
        assert stats["late"] == caller.drops and stats["overflow_discarded"] == 0
        assert stats["resyncs"] == (2 if missed_restart else 1)
        assert stats["empty_ms"] >= 3400
        assert stats["restart_extra_ms"] == (20 if thin_restart and adaptive else 0)
        assert stats["listener_discarded"] == 0
        assert np.max(np.frombuffer(samples[0], "<i2")) > 500
    finally:
        receiver.cancel()
        await asyncio.gather(receiver, return_exceptions=True)


async def test_hangup_cancels_both_links_before_signaling(monkeypatch):
    from unittest.mock import Mock

    from call_probe import sip_media
    from call_probe.network import Impairment

    monkeypatch.setattr(sip_media, "bind_pair", lambda _: (Mock(), Mock()))
    peer = SipPeer(
        None, lambda *_: None, fixture(), network=Impairment(delay_ms=(80, 80))
    )
    peer.media = sip_media.Media(peer)
    for link in peer.media.links.values():
        link.submit(b"pending")

    async def close():
        for link in peer.media.links.values():
            link.submit(b"after hangup")
            assert link.report()["pending"] == 0
            assert link.report()["cancelled"] == 1

    monkeypatch.setattr(peer.dialog, "close", close)
    await peer.close()


def test_wideband_offer_and_peer_codec_order():
    from call_probe.sip_media import negotiate, offer

    cfg = replace(fixture(), codec="prefer")
    body = offer(IP, 18002, KEY, cfg.codec)
    assert "RTP/SAVP 9 0 101" in body
    for order in ["9 0", "0 9"]:
        answer = body.replace("9 0 101", order + " 101")
        assert negotiate(cfg, answer).speech == tuple(map(int, order.split()))
    assert negotiate(cfg, offer(IP, 18002, KEY)).speech == (0,)
    for bad in [
        body.replace("G722/8000", "G722/16000"),
        body.replace("9 0", "9 9"),
        body.replace("101", "110"),
    ]:
        with pytest.raises(ValueError):
            negotiate(cfg, bad)
    with pytest.raises(ValueError):
        negotiate(fixture(), body)


def test_g722_gap_is_pcm_silence_without_advancing_predictor():
    from call_probe.sip_media import PlayoutDecoder

    playback = PlayoutDecoder()
    reference = PlayoutDecoder()
    for i in range(3):
        data = (9, bytes(range(160)))
        frame = playback.frame(data, i * 320)
        assert frame.samples == 320 and frame.sample_rate == 16000
        assert np.array_equal(
            frame.to_ndarray(), reference.frame(data, i * 160).to_ndarray()
        )
        gap = playback.frame(None, i * 320 + 160)
        assert gap.samples == 320 and not gap.to_ndarray().any()
