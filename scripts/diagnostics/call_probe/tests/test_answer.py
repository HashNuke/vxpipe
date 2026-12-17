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
    answer = Answer(root, local_test=True)
    heard = asyncio.Event()

    async def playback(pcm):
        if np.max(np.frombuffer(pcm, "<i2")) > 500:
            heard.set()

    caller = SipPeer(playback, lambda *_: None, fixture(root, caller=True))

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
