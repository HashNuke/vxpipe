"""Private, one-shot caller for authenticated Asterisk test routes."""

import asyncio
import ipaddress
import re
from dataclasses import dataclass
from pathlib import Path

from .media import Microphone
from .sip_media import Media
from .sip_signaling import Dialog


@dataclass(frozen=True, repr=False)
class SipConfig:
    server: str
    port: int
    ip: str
    bind: str
    ca_file: str | Path
    username: str
    password_file: str | Path
    extension: str
    realm: str | None = None
    remote_ports: tuple[int, int] = (18000, 18100)

    conceal: bool = False
    adaptive: bool = False
    codec: str = "pcmu"

    def __post_init__(self):
        if self.codec not in ("pcmu", "prefer", "g722"):
            raise ValueError("invalid SIP codec")
        if type(self.adaptive) is not bool:
            raise ValueError("invalid adaptive setting")
        if type(self.conceal) is not bool:
            raise ValueError("invalid concealment setting")
        if (
            not re.fullmatch(r"(?:[a-z0-9][a-z0-9-]*\.)+[a-z][a-z0-9-]*", self.server)
            or not re.fullmatch(r"[a-zA-Z0-9._-]{1,64}", self.username)
            or not re.fullmatch(r"[0-9]{1,32}", self.extension)
            or not re.fullmatch(r"[a-zA-Z0-9._-]{1,253}", self.realm or self.server)
            or not 1 <= self.port <= 65535
            or not 1 <= self.remote_ports[0] < self.remote_ports[1] <= 65535
        ):
            raise ValueError("invalid private PBX route")
        for value in self.ip, self.bind:
            address = ipaddress.IPv4Address(value)
            if not any(
                address in ipaddress.ip_network(net)
                for net in ("10.0.0.0/8", "172.16.0.0/12", "192.168.0.0/16")
            ):
                raise ValueError("private PBX address required")


class SipPeer:
    def __init__(self, listener, emit, config, *, network=None):
        self.network = network
        self.listener = listener
        self.emit = emit
        self.cfg = config
        self.mic = Microphone(emit)
        self.dialog = Dialog(config)
        self.output = asyncio.Queue(50)
        self.tasks = []
        self.media = None
        self.closed = False
        self.started = False
        self.received = self.played = self.drops = 0

    @property
    def ended(self):
        return self.dialog.ended.is_set()

    async def connect(self, offer):
        if self.started or self.closed:
            raise ValueError("SIP session already used")
        self.started = True
        nonce = None
        if offer is not None:
            grant = await offer({"type": "sip"})
            if (
                not isinstance(grant, dict)
                or grant.get("sip_extension") != self.cfg.extension
            ):
                raise ValueError("private SIP grant extension mismatch")
            nonce = grant.get("sip_nonce")
        if not (offer is None and self.cfg.extension == "600") and (
            not isinstance(nonce, str) or not re.fullmatch(r"[a-f0-9]{32}", nonce)
        ):
            raise ValueError("missing private SIP grant")
        try:
            async with asyncio.timeout(15):
                self.media = Media(self)
                answer = await self.dialog.open(self.media.offer(), nonce)
                self.start_media(answer)
        except BaseException:
            await self.close()
            raise

    def start_media(self, answer, *, incoming=False):
        self.run(self.dialog.watch())
        self.media.start(answer, incoming=incoming)
        if "caller" in self.media.links:
            self.run(self.media.transmit())
        if "reply" in self.media.links:
            self.run(self.media.collect())
        for coroutine in (
            self.media.send(),
            self.media.receive(),
            self.media.reports(),
            self.media.playout(),
            self.listen(),
        ):
            self.run(coroutine)
        self.emit("peer", "connected")

    def run(self, coroutine):
        task = asyncio.create_task(coroutine)
        self.tasks.append(task)
        task.add_done_callback(self.completed)

    def completed(self, task):
        if not self.closed and not task.cancelled():
            self.emit("peer", "failed" if task.exception() else "closed")

    async def listen(self):
        while True:
            await self.listener(await self.output.get())

    async def close(self):
        if self.closed:
            return
        self.closed = True
        self.mic.stop()
        if self.media:
            for link in self.media.links.values():
                link.close()
        try:
            await self.dialog.close()
        finally:
            for task in self.tasks:
                task.cancel()
            await asyncio.gather(*self.tasks, return_exceptions=True)
            if self.media:
                self.media.close()
