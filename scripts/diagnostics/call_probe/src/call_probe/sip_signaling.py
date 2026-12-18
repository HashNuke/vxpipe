"""One private Asterisk dialog on one verified TLS connection."""

import asyncio
import hashlib
import re
import secrets
import ssl
from dataclasses import dataclass
from pathlib import Path
from urllib.request import parse_http_list, parse_keqv_list


@dataclass(repr=False)
class Message:
    start: str
    headers: dict
    body: str

    @property
    def status(self):
        match = re.fullmatch(r"SIP/2.0 ([1-6][0-9]{2}) .*", self.start)
        if not match:
            raise ValueError("unexpected SIP message")
        return int(match[1])


async def response(reader, writer=None):
    try:
        data = await reader.readuntil(b"\r\n\r\n")
        while data == b"\r\n\r\n":
            if writer:
                writer.write(b"\r\n")
                await writer.drain()
            data = await reader.readuntil(b"\r\n\r\n")
        data = data.removeprefix(b"\r\n")
        if len(data) > 16384:
            raise ValueError
        start, *lines = data[:-4].decode("ascii").split("\r\n")
        headers = {}
        for line in lines:
            key, value = line.split(":", 1)
            key = key.strip().lower()
            if key in headers and key in (
                "from",
                "to",
                "via",
                "call-id",
                "cseq",
                "contact",
                "content-length",
                "content-type",
                "www-authenticate",
            ):
                raise ValueError
            headers[key] = value.strip()
        size = int(headers.get("content-length", "-1"))
        if not 0 <= size <= 8192 or "l" in headers or "transfer-encoding" in headers:
            raise ValueError
        return Message(start, headers, (await reader.readexactly(size)).decode("ascii"))
    except (ValueError, asyncio.LimitOverrunError, asyncio.IncompleteReadError):
        raise ValueError("invalid or closed SIP stream") from None


def authorization(cfg, challenge, uri, method="INVITE"):
    """Sign only a challenge for the pinned realm on the verified transport."""
    scheme, _, fields = challenge.partition(" ")
    attrs = parse_keqv_list(parse_http_list(fields))
    nonce = attrs.get("nonce", "")
    realm = attrs.get("realm", "")
    algorithm = attrs.get("algorithm", "MD5").upper()
    if (
        scheme.lower() != "digest"
        or realm != (cfg.realm or cfg.server)
        or algorithm not in ("MD5", "SHA-256")
        or "auth" not in attrs.get("qop", "").split(",")
        or not re.fullmatch(r"[-a-zA-Z0-9/+=.:_]{1,512}", nonce)
    ):
        raise ValueError("unsupported PBX challenge")

    def digest(value):
        return hashlib.new(
            algorithm.lower().replace("-", ""), value.encode()
        ).hexdigest()

    password = Path(cfg.password_file).read_text().rstrip("\r\n")
    cnonce = secrets.token_hex(16)
    a1 = digest(f"{cfg.username}:{realm}:{password}")
    a2 = digest(f"{method}:{uri}")
    proof = digest(f"{a1}:{nonce}:00000001:{cnonce}:auth:{a2}")
    value = (
        f'Digest username="{cfg.username}", realm="{realm}", nonce="{nonce}", '
        f'uri="{uri}", response="{proof}", algorithm={algorithm}, qop=auth, '
        f'nc=00000001, cnonce="{cnonce}"'
    )
    if opaque := attrs.get("opaque"):
        if not re.fullmatch(r"[-a-zA-Z0-9/+=.:_]{1,512}", opaque):
            raise ValueError("invalid PBX challenge")
        value += f', opaque="{opaque}"'
    return value


class Dialog:
    def __init__(self, cfg):
        self.cfg = cfg
        self.call_id = secrets.token_hex(16)
        self.origin = f"<sip:{cfg.username}@{cfg.server}>;tag={secrets.token_hex(10)}"
        self.uri = f"sip:{cfg.extension}@{cfg.server}"
        self.target = f"<{self.uri}>"
        self.sequence = 0
        self.writer = None
        self.connected = False
        self.ended = asyncio.Event()
        self.pending = False

    async def connect(self):
        cfg = self.cfg
        tls = ssl.create_default_context(cafile=str(cfg.ca_file))
        tls.minimum_version = ssl.TLSVersion.TLSv1_3
        self.reader, self.writer = await asyncio.open_connection(
            cfg.ip,
            cfg.port,
            local_addr=(cfg.bind, 0),
            server_hostname=cfg.server,
            ssl=tls,
            ssl_shutdown_timeout=1,
            limit=16384,
        )
        self.local = f"{cfg.bind}:{self.writer.get_extra_info('sockname')[1]}"

    async def open(self, body, nonce):
        await self.connect()
        cfg = self.cfg
        extra = [f"X-Vxpipe-Diagnostic: {nonce}"] if nonce else []
        result = await self.invite(body, extra)
        if result.status == 401:
            auth = authorization(
                cfg, result.headers.get("www-authenticate", ""), self.uri
            )
            result = await self.invite(body, [*extra, f"Authorization: {auth}"])
        if result.status != 200:
            raise ValueError(f"SIP call rejected ({result.status})")
        if result.headers.get("content-type", "").lower() != "application/sdp":
            raise ValueError("missing PBX media answer")
        return result.body

    async def invite(self, body, extra):
        self.sequence += 1
        self.branch = secrets.token_hex(12)
        self.pending = True
        await self.send("INVITE", self.branch, extra, body)
        while True:
            result = await response(self.reader, self.writer)
            if (
                result.headers.get("call-id") != self.call_id
                or result.headers.get("cseq") != f"{self.sequence} INVITE"
            ):
                raise ValueError("unmatched PBX reply")
            if result.status >= 200:
                break
        self.pending = False
        to = result.headers["to"]
        if result.status == 200:
            contact = result.headers.get("contact", "")
            match = re.fullmatch(
                r"<(sip:(?:[a-zA-Z0-9_.-]+@)?([0-9.]+):(\d+);transport=tls)>",
                contact,
                re.IGNORECASE,
            )
            if not match or (match[2], int(match[3])) != (self.cfg.ip, self.cfg.port):
                raise ValueError("unapproved PBX contact")
            self.uri = match[1]
            self.target = to
            self.connected = True
            await self.send("ACK", secrets.token_hex(12))
        else:
            await self.send("ACK", self.branch, to=to)
        return result

    async def send(self, method, branch, extra=(), body="", to=None):
        headers = [
            f"{method} {self.uri} SIP/2.0",
            f"Via: SIP/2.0/TLS {self.local};branch=z9hG4bK{branch};rport",
            "Max-Forwards: 8",
            f"From: {self.origin}",
            f"To: {to or self.target}",
            f"Call-ID: {self.call_id}",
            f"CSeq: {self.sequence} {method}",
            f"Contact: <sip:{self.cfg.username}@{self.local};transport=tls>",
            *extra,
        ]
        if body:
            headers.append("Content-Type: application/sdp")
        headers.append(f"Content-Length: {len(body)}")
        self.writer.write(("\r\n".join(headers) + "\r\n\r\n" + body).encode("ascii"))
        await self.writer.drain()

    async def watch(self):
        while not self.ended.is_set():
            msg = await response(self.reader, self.writer)
            if msg.headers.get("call-id") != self.call_id:
                continue
            if msg.start.startswith("SIP/2.0 "):
                if (
                    msg.headers.get("cseq") == f"{self.sequence} BYE"
                    and msg.status == 200
                ):
                    self.ended.set()
                continue
            method = msg.start.split(" ", 1)[0]
            if method == "ACK":
                continue
            supported = method in ("BYE", "OPTIONS")
            lines = [
                "SIP/2.0 200 OK" if supported else "SIP/2.0 405 Method Not Allowed"
            ]
            for field in ("Via", "From", "To", "Call-ID", "CSeq"):
                lines.append(f"{field}: {msg.headers[field.lower()]}")
            self.writer.write(
                ("\r\n".join(lines) + "\r\nContent-Length: 0\r\n\r\n").encode("ascii")
            )
            await self.writer.drain()
            if method == "BYE":
                self.ended.set()

    async def hangup(self):
        if self.connected and not self.ended.is_set():
            self.sequence += 1
            await self.send("BYE", secrets.token_hex(12))
            await self.ended.wait()
        elif self.pending:
            await self.send("CANCEL", self.branch)

    async def close(self):
        if not self.writer:
            return
        try:
            async with asyncio.timeout(3):
                await self.hangup()
        except (TimeoutError, OSError):
            pass
        finally:
            self.writer.close()
            try:
                await self.writer.wait_closed()
            except OSError:
                pass
