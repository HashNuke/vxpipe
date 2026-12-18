"""One bounded diagnostic call. All commands execute on its event loop."""

import asyncio
import hashlib
import time
import uuid
from collections import deque

from .api import ProbeError, segment
from .evidence import Evidence
from .media import Peer
from .speech import SynthesisError


class Session:
    def __init__(self, name, api, speech, peer_factory=Peer):
        self.name = segment(name)
        self.api = api
        self.speech = speech
        self.id = uuid.uuid4().hex
        self.start_time = time.monotonic()
        self.log = deque(maxlen=1024)
        self.changed = asyncio.Event()
        self.terminated = asyncio.Event()
        self.capture = Evidence(sip=getattr(api, "sip", False))

        async def listener(pcm):
            self.capture.add("playout", pcm, 16000)
            await speech.listen(pcm)

        self.peer = peer_factory(listener, self.emit)
        self.peer.mic.tap = self.capture.add
        self.peer.tap = self.capture.add
        self.cursor = 0
        self.commands = {}
        self.tasks = set()
        self.state = "idle"
        self.busy = None
        self.expiry = None
        self.stop_task = None

    def emit(self, kind, value):
        if kind == "speech_finished" and self.busy == value:
            self.busy = None
        self.cursor += 1
        self.log.append(
            {
                "cursor": self.cursor,
                "at_ms": round((time.monotonic() - self.start_time) * 1000),
                "kind": kind,
                "value": value,
            }
        )
        self.changed.set()
        if self.state in ("starting", "ready") and (
            kind in ("provider_error", "media_error", "track_ended")
            or kind == "peer"
            and value in ("failed", "closed")
        ):
            self.stop(kind)

    async def events(self, after_cursor, wait_ms):
        if not 0 <= wait_ms <= 10000 or after_cursor < 0:
            raise ProbeError("invalid event window")
        if self.cursor <= after_cursor and not self.terminated.is_set() and wait_ms:
            self.changed.clear()
            try:
                await asyncio.wait_for(self.changed.wait(), wait_ms / 1000)
            except TimeoutError:
                pass
        rows = [r for r in self.log if r["cursor"] > after_cursor]
        return {
            "events": rows,
            "gap": bool(rows and rows[0]["cursor"] > after_cursor + 1),
            "next_cursor": self.cursor,
            "timeout": not rows,
        }

    def command(self, rid, kind, content=""):
        segment(rid)
        tag = kind, hashlib.sha256(content.encode()).digest()
        if rid in self.commands:
            old, result = self.commands[rid]
            if old != tag:
                raise ProbeError("request ID conflict")
            return result
        if len(self.commands) >= 256 and kind != "end":
            raise ProbeError("command budget exhausted")
        return None

    def remember(self, rid, kind, result, content=""):
        self.commands[rid] = ((kind, hashlib.sha256(content.encode()).digest()), result)
        return result

    def spawn(self, job):
        task = asyncio.create_task(job)
        self.tasks.add(task)
        task.add_done_callback(self.tasks.discard)

    async def start(self, request_id):
        existing = self.command(request_id, "start")
        if existing:
            return existing
        if self.state != "idle":
            raise ProbeError("already started")
        self.start_time = time.monotonic()
        self.state = "starting"
        try:
            async with asyncio.timeout(35):
                info = await self.api.prepare(self.name, request_id)
                self.capture.enable(info.get("recording"))
                self.emit("admitted", self.api.call_id)
                self.remaining = min(4000, info["max_characters"])
                duration = min(180, info["max_duration_ms"] / 1000)
                # Reserve time for media close, hangup and final status while
                # the server can still authorize retention of the report.
                self.deadline = self.start_time + duration - min(12, duration / 4)
                self.spawn(self.lease(info["lease_ms"]))
                await self.speech.start(info["voice_id"], self.emit)
                await self.peer.connect(self.api.offer)
                if self.stop_task:
                    raise ProbeError("admission interrupted")
                self.state = "ready"
                self.emit("ready", self.api.revision)
                return self.remember(
                    request_id,
                    "start",
                    {
                        "probe_id": self.id,
                        "state": "ready",
                        "call_id": self.api.call_id,
                        "revision": self.api.revision,
                    },
                )
        except BaseException as exc:
            await asyncio.shield(self.stop("start_failed"))
            if isinstance(exc, (asyncio.CancelledError, ProbeError)):
                raise
            raise ProbeError("call setup failed") from None

    async def lease(self, ms):
        try:
            while ms > 0:
                remaining = self.deadline - time.monotonic()
                if remaining <= 0:
                    break
                await asyncio.sleep(min(ms / 3000, remaining))
                if time.monotonic() >= self.deadline:
                    break
                async with asyncio.timeout(
                    min(ms / 2000, self.deadline - time.monotonic())
                ):
                    ms = await self.api.renew()
        except Exception:  # noqa: BLE001 - never include provider or transport exception details
            self.emit("renewal_failed", None)
        else:
            if ms > 0 and time.monotonic() >= self.deadline:
                self.stop("duration_limit")
                return
        self.capture.enable(False)
        self.stop("lease_expired")

    async def say(self, request_id, text):
        if not isinstance(text, str) or not text.strip() or len(text) > 300:
            raise ProbeError("invalid text")
        existing = self.command(request_id, "say", text)
        if existing:
            return existing
        if self.state != "ready" or self.busy or len(text) > self.remaining:
            raise ProbeError("not ready or over budget")
        self.remaining -= len(text)
        uid = self.busy = uuid.uuid4().hex
        self.spawn(self.synthesize(uid, text))
        return self.remember(request_id, "say", {"utterance_id": uid}, text)

    async def synthesize(self, uid, text):
        try:
            async with asyncio.timeout(15):
                pcm = await self.speech.synthesize(text)
        except Exception as exc:  # noqa: BLE001 - never forward worker errors
            reason = "provider_failure"
            if isinstance(exc, SynthesisError):
                reason = str(exc)
            elif isinstance(exc, TimeoutError):
                reason = "timeout"
            self.emit("synthesis_error", {"utterance_id": uid, "reason": reason})
            self.emit("provider_error", uid)
            return
        if self.state == "ready":
            try:
                self.peer.mic.put(uid, pcm)
            except Exception:  # noqa: BLE001 - contain microphone errors
                self.emit("media_error", uid)

    def stop(self, reason):
        if self.stop_task is None:
            self.state = "ending"
            self.stop_task = asyncio.create_task(self.shutdown(reason))
        return self.stop_task

    async def end(self, request_id):
        existing = self.command(request_id, "end")
        if existing:
            return existing
        result = await asyncio.shield(self.stop("requested"))
        return self.remember(request_id, "end", result)

    async def shutdown(self, reason):
        for t in list(self.tasks):
            t.cancel()
        await asyncio.gather(*self.tasks, return_exceptions=True)

        async def close(resource):
            try:
                await asyncio.wait_for(resource.close(), 3)
            except Exception:  # noqa: BLE001 - contain external worker errors
                self.emit("close_incomplete", None)

        await asyncio.gather(close(self.peer), close(self.speech))
        self.state = "unconfirmed"
        if self.api.call_id:
            try:
                status = await asyncio.wait_for(self.api.hangup(), 5)
                if status in ("ending", "ended"):
                    self.state = status
            except Exception:  # noqa: BLE001 - never include provider or transport exception details
                self.emit("hangup_failed", None)
            try:
                async with asyncio.timeout(3):
                    for delay in (0, 0.12, 0.3, 0.6, 1):
                        if self.state == "ended":
                            break
                        await asyncio.sleep(delay)
                        if (await self._evidence()).get("state") == "ended":
                            self.state = "ended"
            except Exception:  # noqa: BLE001 - never include provider or transport exception details
                self.emit("status_unavailable", None)
        self.expiry = asyncio.get_running_loop().call_later(295, self.purge)
        self.emit("end", {"state": self.state, "reason": reason})
        self.terminated.set()
        return {"state": self.state, "reason": reason}

    def summary(self, evidence):
        return {
            key: evidence[key]
            for key in ("coverage", "audio_quality", "latency", "timeline")
            if key in evidence
        }

    def purge(self):
        if self.expiry:
            self.expiry.cancel()
        self.capture.enable(False)
        self.log.clear()
        self.commands.clear()
        self.expired = True
        asyncio.create_task(self.api.client.aclose())

    async def close(self):
        await asyncio.shield(self.stop("closed"))
        self.purge()
        await self.api.client.aclose()

    async def _evidence(self):
        try:
            report = await self.api.evidence()
        except Exception:
            self.capture.enable(False)
            raise
        self.capture.authorize(report)
        return report

    async def clip(self, stage, reference):
        # A local operator can listen after a fresh server check. Never an MCP payload.
        await self._evidence()
        if not self.capture.enabled:
            raise ProbeError("audio withheld")
        return self.capture.clip(stage, reference)

    async def report(self, window=10):
        report = {"coverage": "unavailable"}
        if self.api.call_id and not getattr(self, "expired", False):
            try:
                evidence = await self._evidence()
                report = self.summary(evidence)
                report["receiver"] = {
                    k: getattr(self.peer, k, None)
                    for k in ("received", "played", "drops")
                }
                media = getattr(self.peer, "media", None)
                if playback := getattr(media, "playback_report", None):
                    report["receiver"]["playback"] = playback()
                if links := getattr(media, "links", None):
                    report["receiver"]["network"] = {
                        lane: link.report() for lane, link in links.items()
                    }
                inbound = getattr(self.peer, "inbound_stats", None)
                try:
                    report["receiver"]["inbound_rtp"] = (
                        await inbound() if inbound else None
                    )
                except Exception:  # noqa: BLE001 - optional receiver telemetry
                    report["receiver"]["inbound_rtp"] = None
                report["comparison"] = await self.capture.compare_window(
                    evidence, window
                )
            except ProbeError:
                self.capture.enable(False)
            except Exception:  # noqa: BLE001 - never include provider or transport exception details
                self.emit("comparison_unavailable", None)
        return dict(
            probe_id=self.id,
            call_id=self.api.call_id,
            state=self.state,
            events=list(self.log),
            **report,
        )
