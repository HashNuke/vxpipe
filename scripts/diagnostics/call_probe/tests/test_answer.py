import asyncio
import base64
import os
from pathlib import Path

import numpy as np
import pytest

from call_probe.answer import Answer, accepted_offer, fixture
from call_probe.sip import SipPeer
from call_probe.sip_signaling import Message


def test_private_transfer_only_accepts_approved_origin_and_sdes():
    cfg = fixture(Path("/test"))
    assert cfg.username == "1002"
    assert cfg.ip == "172.20.0.2"
    key = base64.b64encode(bytes(range(30))).decode()
    body = (
        "v=0\r\nc=IN IP4 172.20.0.2\r\nm=audio 18002 RTP/SAVP 0 101\r\n"
        "a=rtpmap:0 PCMU/8000\r\n"
        f"a=crypto:2 AES_CM_128_HMAC_SHA1_80 inline:{key}\r\n"
    )
    invite = Message(
        "INVITE sip:1002@172.20.0.1:50000;transport=TLS SIP/2.0",
        {
            "from": '"Caller" <sip:2001@pbx.vxpipe.test>;tag=a',
            "content-type": "application/sdp",
            "cseq": "4 INVITE",
            "contact": "<sip:2001@172.20.0.2:5061;transport=TLS>",
        },
        body,
    )
    assert accepted_offer(cfg, invite, "2001")[0] == "2"
    for other in (
        Message(
            invite.start, {**invite.headers, "from": "<sip:1001@pbx.vxpipe.test>"}, body
        ),
        Message(invite.start, invite.headers, body.replace("RTP/SAVP", "RTP/AVP")),
        Message(invite.start.replace("1002", "1003"), invite.headers, body),
        Message(
            invite.start, invite.headers, body.replace("172.20.0.2", "192.168.0.1")
        ),
    ):
        with pytest.raises(ValueError):
            accepted_offer(cfg, other, "2001")


@pytest.mark.skipif(
    not os.environ.get("VXPIPE_PRIVATE_TRANSFER"),
    reason="isolated Asterisk private 1001 to 1002 test only",
)
async def test_real_private_transfer_answer_and_both_media_directions():
    root = Path(os.environ["VXPIPE_PRIVATE_TRANSFER"])
    codec = os.environ.get("VXPIPE_PRIVATE_CODEC", "pcmu")
    answer = Answer(root, local_test=True, codec=codec)
    heard = asyncio.Event()

    async def playback(pcm):
        if np.max(np.frombuffer(pcm, "<i2")) > 500:
            heard.set()

    caller = SipPeer(playback, lambda *_: None, fixture(root, caller=True, codec=codec))

    async def grant(_):
        return {"sip_extension": "1002", "sip_nonce": "a" * 32}

    task = asyncio.create_task(answer.run())
    try:
        async with asyncio.timeout(15):
            await answer.registered.wait()
            await caller.connect(grant)
            caller.mic.put(
                "request",
                (np.sin(np.arange(48000) * 0.06) * 10000).astype("<i2").tobytes(),
            )
            await answer.heard.wait()
            await heard.wait()
            await caller.close()
            await task
            assert caller.ended and answer.ended and answer.removed
            assert caller.received and answer.received
    finally:
        await caller.close()
        if not task.done():
            task.cancel()
        await asyncio.gather(task, return_exceptions=True)


def test_witness_accepts_once_with_negotiated_digit_after_briefing(monkeypatch):
    from call_probe import sip_media
    from call_probe.sip_media import Media

    monkeypatch.setattr(sip_media, "bind_pair", lambda _: (None, None))

    media = Media(type("Peer", (), {"cfg": fixture(Path("/test"))})())
    # Never schedule keypad packets for a PCMU-only connection.
    with pytest.raises(ValueError):
        media.accept_transfer()
    media.telephone_events = True
    media.accept_transfer()
    packets = [
        media.outgoing(65532 + i, 0xFFFFFF00 + 160 * i, 0, b"voice") for i in range(9)
    ]
    assert [p.payload_type for p in packets] == [101] * 8 + [0]
    assert [p.sequence_number for p in packets] == [
        65532,
        65533,
        65534,
        65535,
        0,
        1,
        2,
        3,
        4,
    ]
    assert {p.timestamp for p in packets[:-1]} == {0xFFFFFF00}
    assert [p.marker for p in packets] == [1, 0, 0, 0, 0, 0, 0, 0, 1]
    assert all(p.payload[0] == 1 for p in packets[:-1])
    assert [int.from_bytes(p.payload[2:], "big") for p in packets[:-1]] == [
        160,
        320,
        480,
        640,
        800,
        960,
        960,
        960,
    ]
    assert [bool(p.payload[1] & 128) for p in packets[:-1]] == [False] * 5 + [True] * 3
    assert packets[-1].payload == b"voice"
    with pytest.raises(ValueError):
        media.accept_transfer()


async def test_acceptance_requires_opt_in_and_received_briefing():
    from unittest.mock import Mock

    answer = Answer(Path("/test"), accept=True)
    answer.peer.media = Mock()
    answer.stopped.set()
    answer.heard.set()
    await answer.playback(bytes(48000))
    answer.peer.media.accept_transfer.assert_not_called()
    answer.stopped.clear()
    answer.confirm_requested = False
    await answer.playback(bytes(48000))
    answer.peer.media.accept_transfer.assert_not_called()
    with pytest.raises(ValueError):
        Answer(Path("/test"), local_test=True, accept=True)


async def test_staff_keypad_waits_for_the_end_of_a_late_briefing():
    from unittest.mock import Mock

    answer = Answer(Path("/test"), accept=True)
    answer.peer.media = Mock()
    silence = bytes(640)
    speech = np.full(320, -2000, dtype="<i2").tobytes()
    for _ in range(600):
        await answer.playback(silence)
    answer.peer.media.accept_transfer.assert_not_called()
    await answer.playback(speech)
    for _ in range(65):
        await answer.playback(silence)
    await answer.playback(speech)
    for _ in range(65):
        await answer.playback(silence)
    answer.peer.media.accept_transfer.assert_not_called()
    for _ in range(12):
        await answer.playback(silence)
    answer.peer.media.accept_transfer.assert_called_once()
    await answer.playback(speech)
    for _ in range(100):
        await answer.playback(silence)
    answer.peer.media.accept_transfer.assert_called_once()


def test_witness_requires_one_unambiguous_keypad_mapping():
    from call_probe.sip_sdp import digit_one_available

    sdp = "m=audio 18002 RTP/SAVP 0 101\r\na=rtpmap:101 telephone-event/8000\r\n"
    assert digit_one_available(sdp, 18002)
    assert digit_one_available(sdp + "a=fmtp:101 0-16\r\n", 18002)
    assert not digit_one_available(sdp + "a=fmtp:101 2-9\r\n", 18002)
    assert not digit_one_available(sdp + "a=rtpmap:101 PCMU/8000\r\n", 18002)
    assert not digit_one_available(sdp.replace("0 101", "0"), 18002)


async def test_staff_without_negotiated_keypad_remains_passive(capsys):
    from unittest.mock import Mock

    answer = Answer(Path("/test"), accept=True)
    answer.peer.media = Mock(telephone_events=False)
    answer.heard.set()
    await answer.playback(bytes(48000))
    await answer.playback(bytes(48000))
    answer.peer.media.accept_transfer.assert_not_called()
    assert capsys.readouterr().out.count("keypad unavailable") == 1


def test_staff_selects_offered_codec_and_event_intersection():
    from dataclasses import replace

    from call_probe.sip_media import negotiate, offer

    cfg = replace(fixture(Path("/test")), codec="prefer")
    body = offer(cfg.ip, 18002, bytes(30), "prefer").replace("101", "110")
    media = negotiate(cfg, body.replace("9 0", "0 9"), incoming=True)
    assert media.speech == (9,)
    assert media.event == 110
    assert negotiate(cfg, body.replace("0-15", "2-9"), incoming=True).event is None


def test_witness_advertises_only_the_offered_event_intersection():
    from call_probe.sip_sdp import negotiate, offer

    cfg = fixture(Path("/test"))
    body = offer(cfg.ip, 18002, bytes(30)).replace("0-15", "1,3-5,16")
    result = negotiate(cfg, body, incoming=True)
    assert result.digits == (1, 3, 4, 5)
    assert "a=fmtp:101 1,3,4,5" in offer(
        cfg.bind, 30002, bytes(30), "pcmu", result.event, result.digits
    )


async def test_keypad_slots_do_not_advance_the_g722_predictor(monkeypatch):
    from types import SimpleNamespace
    from unittest.mock import AsyncMock, Mock

    from call_probe import sip_media

    monkeypatch.setattr(sip_media, "bind_pair", lambda _: (None, None))
    encoder = Mock()
    encoder.encode.return_value = ([bytes(160)], 0)
    monkeypatch.setattr(sip_media, "G722Encoder", lambda: encoder)
    mic = SimpleNamespace(recv=AsyncMock(side_effect=range(9)))
    media = sip_media.Media(SimpleNamespace(cfg=fixture(Path("/test")), mic=mic))
    media.speech = (9,)
    media.sender = SimpleNamespace(protect=lambda packet: packet)
    media.telephone_events = True
    sent = []
    media.links["caller"] = SimpleNamespace(submit=sent.append)
    media.accept_transfer()
    with pytest.raises(StopAsyncIteration):
        await media.send()
    packets = [sip_media.RtpPacket.parse(data) for data in sent]
    assert [p.payload_type for p in packets] == [101] * 8 + [9]
    encoder.encode.assert_called_once_with(8)
    assert packets[-1].timestamp == (packets[0].timestamp + 8 * 160) % (1 << 32)
