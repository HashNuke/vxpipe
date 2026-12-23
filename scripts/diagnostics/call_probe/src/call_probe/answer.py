"""A one-call transfer witness for the isolated private Asterisk fixture."""

import argparse
import asyncio
import re
import secrets
import sys
from pathlib import Path

import numpy as np

from .sip import SipConfig, SipPeer
from .sip_media import Media
from .sip_sdp import negotiate
from .sip_sdp import offer as render
from .sip_signaling import authorization, response


def fixture(root, *, caller=False, codec="pcmu"):
    user = "1001" if caller else "1002"
    return SipConfig(
        "pbx.vxpipe.test",
        5061,
        "172.20.0.2",
        "172.20.0.1",
        root / "ca.crt",
        user,
        root / f"{user}.password",
        "1002",
        codec=codec,
    )


def accepted_offer(cfg, message, origin):
    h = message.headers
    if not (
        message.start.startswith(f"INVITE sip:{cfg.username}@{cfg.bind}:")
        and h.get("content-type", "").lower() == "application/sdp"
        and re.fullmatch(r"[0-9]+ INVITE", h.get("cseq", ""))
        and re.search(rf"<sip:{re.escape(origin)}@", h.get("from", ""))
        and re.fullmatch(
            rf"<sip:(?:[a-zA-Z0-9_.-]+@)?{re.escape(cfg.ip)}:{cfg.port};transport=tls>",
            h.get("contact", ""),
            re.IGNORECASE,
        )
    ):
        raise ValueError("unexpected private call")

    lines = message.body.splitlines()
    for line in lines:
        selected = re.fullmatch(
            r"a=crypto:([1-9][0-9]{0,8}) AES_CM_128_HMAC_SHA1_80 inline:(.+)", line
        )
        if selected:
            sdp = "\r\n".join(row for row in lines if not row.startswith("a=crypto:"))
            sdp += f"\r\na=crypto:1 AES_CM_128_HMAC_SHA1_80 inline:{selected[2]}\r\n"
            negotiate(cfg, sdp, incoming=True)
            return selected[1], sdp
    raise ValueError("no compatible private media offer")


class Registration:
    """Register for five minutes at most on the same connection as the call."""

    def __init__(self, dialog):
        self.dialog = dialog
        self.call_id = dialog.call_id
        self.origin = dialog.origin
        self.sequence = 0

    async def request(self, ttl):
        d = self.dialog
        d.uri = f"sip:{d.cfg.server}"
        d.origin = self.origin
        d.target = self.origin.split(";tag=")[0]
        d.call_id = self.call_id
        headers = [f"Expires: {ttl}"]
        for attempt in range(2):
            self.sequence += 1
            d.sequence = self.sequence
            await d.send("REGISTER", secrets.token_hex(12), headers)
            reply = await response(d.reader, d.writer)
            if (
                reply.headers.get("call-id") != self.call_id
                or reply.headers.get("cseq") != f"{self.sequence} REGISTER"
            ):
                raise ValueError("unexpected registration response")
            if reply.status == 200:
                contact = reply.headers.get("contact", "").lower()
                present = f"sip:{d.cfg.username}@{d.local};transport=tls" in contact
                if present != bool(ttl):
                    raise ValueError("unconfirmed private contact")
                return
            if reply.status != 401 or attempt:
                raise ValueError("private registration unavailable")
            signed = authorization(
                d.cfg, reply.headers.get("www-authenticate", ""), d.uri, "REGISTER"
            )
            headers.append(f"Authorization: {signed}")


class Answer:
    def __init__(self, root, *, local_test=False, accept=False, codec="pcmu"):
        if local_test and accept:
            raise ValueError("keypad acceptance requires the approved transfer source")
        self.confirm_requested = accept
        self.quiet_samples = 0
        self.origin = "1001" if local_test else "2001"
        self.cfg = self.receiver(root, codec)
        self.heard = asyncio.Event()
        self.registered = asyncio.Event()
        self.removed = False
        self.stopped = asyncio.Event()
        self.peer = SipPeer(self.playback, self.event, self.cfg)
        self.dialog = self.peer.dialog
        self.registration = Registration(self.dialog)

    def receiver(self, root, codec):
        return fixture(root, codec=codec)

    def greeting(self):
        return (np.sin(np.arange(24000) * 0.075) * 6000).astype("<i2").tobytes()

    @property
    def received(self):
        return self.peer.received

    @property
    def ended(self):
        return self.peer.ended

    def event(self, kind, value=None):
        if kind == "peer" and value in ("closed", "failed"):
            self.stopped.set()

    async def playback(self, pcm):
        if np.max(np.abs(np.frombuffer(pcm, "<i2").astype(np.int32))) > 500:
            self.heard.set()
            self.quiet_samples = 0
        elif (
            self.confirm_requested and self.heard.is_set() and not self.stopped.is_set()
        ):
            # Wait through the private briefing and a 1.5 s pause on the
            # 16 kHz playout clock. Never press a second time after joining.
            self.quiet_samples += len(pcm) // 2
            if self.quiet_samples >= 24000:
                self.confirm_requested = False
                if not self.peer.media.telephone_events:
                    print("Private transfer keypad unavailable", flush=True)
                    return
                self.peer.media.accept_transfer()
                print("Private transfer acceptance scheduled", flush=True)

    async def accept(self):
        d = self.dialog
        msg = await response(d.reader, d.writer)
        tag, offer = accepted_offer(self.cfg, msg, self.origin)
        self.peer.media = Media(self.peer)
        media = self.peer.media
        result = negotiate(self.cfg, offer, incoming=True)
        codec = "g722" if result.speech == (9,) else "pcmu"
        answer = render(
            self.cfg.bind,
            media.audio.getsockname()[1],
            media.key,
            codec,
            result.event,
            result.digits,
        ).replace("a=crypto:1 ", f"a=crypto:{tag} ")
        d.target = msg.headers["from"]
        d.origin = msg.headers["to"] + ";tag=" + secrets.token_hex(10)
        d.call_id = msg.headers["call-id"]
        d.uri = msg.headers["contact"][1:-1]
        headers = [
            "SIP/2.0 200 OK",
            f"Via: {msg.headers['via']}",
            f"From: {d.target}",
            f"To: {d.origin}",
            f"Call-ID: {d.call_id}",
            f"CSeq: {msg.headers['cseq']}",
            f"Contact: <sip:{self.cfg.username}@{d.local};transport=tls>",
            "Content-Type: application/sdp",
            f"Content-Length: {len(answer)}",
        ]
        d.writer.write(("\r\n".join(headers) + "\r\n\r\n" + answer).encode("ascii"))
        await d.writer.drain()
        d.connected = True
        self.peer.start_media(offer, incoming=True)
        self.peer.mic.put("answered", self.greeting())
        print("Private transfer answered", file=sys.stderr, flush=True)

    async def run(self):
        try:
            async with asyncio.timeout(10):
                await self.dialog.connect()
                await self.registration.request(300)
                self.registered.set()
                print(
                    "Private transfer receiver registered", file=sys.stderr, flush=True
                )
            async with asyncio.timeout(240):
                await self.accept()
                await self.stopped.wait()
        finally:
            self.stopped.set()
            try:
                async with asyncio.timeout(5):
                    await self.dialog.hangup()
                    if self.registered.is_set():
                        await self.registration.request(0)
                        self.removed = True
            finally:
                await self.peer.close()


async def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--accept", action="store_true", help="press 1 after the test briefing"
    )
    parser.add_argument("--codec", choices=["pcmu", "prefer", "g722"], default="pcmu")
    args = parser.parse_args()
    answer = Answer(
        Path.home() / ".local/state/vxpipe/qa-pbx", accept=args.accept, codec=args.codec
    )
    try:
        await answer.run()
    except (OSError, ValueError, TimeoutError, KeyError, RuntimeError):
        raise SystemExit("Private transfer did not complete") from None
    if not answer.ended or not answer.removed:
        raise SystemExit("Private transfer cleanup unconfirmed")
    print(
        f"Transfer ended. Received {answer.received} audio frames. Registration removed."
    )


if __name__ == "__main__":
    asyncio.run(main())
