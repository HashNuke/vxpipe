import asyncio
import json

import httpx
import pytest

from call_probe.api import API
from call_probe.session import ProbeError, Session


class Peer:
    def __init__(self, listener, emit):
        self.emit = emit
        self.mic = self
        self.said = []
        self.closed = False

    async def connect(self, offer):
        assert (await offer({"type": "offer", "sdp": "test"}))["type"] == "answer"

    def put(self, uid, pcm):
        self.said.append(pcm)
        self.emit("speech_started", uid)

    async def close(self):
        self.closed = True


class Speech:
    async def start(self, voice, emit):
        self.emit = emit
        self.done = asyncio.Event()

    async def synthesize(self, text):
        if text == "break":
            raise RuntimeError("private")
        self.done.set()
        return b"\0" * 1920

    async def listen(self, pcm):
        pass

    async def close(self):
        pass


@pytest.fixture
def scenario():
    paths = []

    def respond(request):
        paths.append(request.url.path)
        auth = request.headers.get("authorization")
        path = request.url.path
        if path.endswith("/sessions"):
            assert auth == "Bearer join"
            result = {"session": {"transport": {"request_data": {"session_id": "rtc"}}}}
        elif path.endswith("/offer"):
            assert auth is None and json.loads(request.content)["requestData"] == {
                "session_id": "rtc"
            }
            result = {"type": "answer"}
        else:
            assert auth == "Bearer private"
            if path.endswith("/calls"):
                assert json.loads(request.content) == {
                    "diagnostics": {
                        "profile": "lab",
                        "revision": 4,
                        "request_id": "open",
                    }
                }
                result = {
                    "call": {"call_id": "c"},
                    "join_token": {"token": "join"},
                    "diagnostics": {
                        "grant": "sensitive",
                        "profile": "lab",
                        "revision": 4,
                        "transcription": True,
                        "recording": False,
                        "voice_id": "one",
                        "lease_ms": 15000,
                        "max_duration_ms": 180000,
                        "max_characters": 8,
                    },
                }
            elif path.endswith("/hangup"):
                result = {"status": "ended"}
            else:
                assert request.headers["x-vxpipe-probe-grant"] == "sensitive"
                result = {
                    "state": "running",
                    "call_id": "c",
                    "revision": 4,
                    "recording": False,
                    "evidence": {"stages": []},
                    "coverage": {},
                }
        return httpx.Response(200, json=result)

    api = API(
        "https://example.test",
        "t",
        "p",
        4,
        "private",
        transport=httpx.MockTransport(respond),
    )
    return Session("lab", api, Speech(), Peer), paths


async def test_call_scope_and_idempotency(scenario):
    run, paths = scenario
    opened = await run.start("open")
    assert await run.start("open") == opened
    assert opened["state"] == "ready"
    said = await run.say("one", "Hi")
    assert await run.say("one", "Hi") == said
    await asyncio.wait_for(run.speech.done.wait(), 1)
    assert len(run.peer.said) == 1
    with pytest.raises(ProbeError):
        await run.say("two", "Wait")
    run.emit("speech_finished", said["utterance_id"])
    with pytest.raises(ProbeError):
        await run.say("one", "other")
    with pytest.raises(ProbeError):
        await run.say("two", "too long")
    assert "sensitive" not in json.dumps(await run.report())
    assert (await run.report())["receiver"]["inbound_rtp"] is None
    result = await run.end("stop")
    assert result["state"] == "ended"
    assert await run.end("stop") == result
    assert run.peer.closed
    assert paths.count("/api/tenants/t/calls/c/hangup") == 1


async def test_events_gap_and_failure(scenario):
    run, _ = scenario
    await run.start("open")
    for i in range(1100):
        run.emit("listener_gap", i)
    batch = await run.events(0, 0)
    assert batch["gap"] and len(batch["events"]) == 1024
    uid = (await run.say("one", "break"))["utterance_id"]
    await asyncio.wait_for(run.terminated.wait(), 1)
    assert run.peer.closed
    assert "private" not in json.dumps(await run.events(batch["next_cursor"], 0))
    events = (await run.events(batch["next_cursor"], 0))["events"]
    assert [
        (e["kind"], e["value"]) for e in events if e["kind"].endswith("_error")
    ] == [
        ("synthesis_error", {"utterance_id": uid, "reason": "provider_failure"}),
        ("provider_error", uid),
    ]


@pytest.mark.parametrize(
    "origin",
    ["http://example.test", "https://evil@trusted.test", "https://example.test/path"],
)
def test_profile_requires_private_loopback_or_https_origin(origin):
    with pytest.raises(ValueError):
        API(origin, "t", "p", 4, "key")


async def test_hangup_reconciles_then_report_reauthorizes(scenario):
    run, _ = scenario
    run.start_time -= 300
    await run.start("open")
    assert run.deadline > asyncio.get_running_loop().time()

    async def hangup():
        return "ending"

    states = iter(["running", "ended"])

    async def evidence():
        return {"state": next(states), "timeline": ["private"]}

    run.api.hangup = hangup
    run.api.evidence = evidence
    assert (await run.end("stop"))["state"] == "ended"
    assert "private" not in json.dumps(await run.report())


async def test_sip_returns_only_bound_destination_and_nonce():
    def respond(request):
        return httpx.Response(
            200,
            json={
                "call": {"call_id": "c"},
                "diagnostics": {
                    "grant": "sensitive",
                    "profile": "lab",
                    "revision": 4,
                    "transcription": True,
                    "sip_nonce": "abc",
                    "sip_extension": "2001",
                },
            },
        )

    api = API(
        "https://example.test",
        "t",
        "p",
        4,
        "private",
        sip=True,
        transport=httpx.MockTransport(respond),
    )
    await api.prepare("lab", "open")
    assert await api.offer({}) == {"sip_extension": "2001", "sip_nonce": "abc"}
    await api.client.aclose()


async def test_duration_stop_leaves_time_for_reconciliation(scenario):
    run, _ = scenario
    await run.start("open")
    # Leave the server grant alive through media close and hangup.
    assert 165 <= run.deadline - run.start_time <= 169
    run.capture.enable(True)
    run.deadline = 0
    await run.lease(15000)
    await run.terminated.wait()
    assert run.state == "ended"
    assert run.capture.enabled


@pytest.mark.parametrize("timeout", [True, False])
async def test_pre_playback_failure_is_reported_before_shutdown(scenario, timeout):
    from call_probe.speech import SynthesisError

    run, _ = scenario
    await run.start("open")

    async def fail(_text):
        raise TimeoutError() if timeout else SynthesisError("empty_audio")

    run.speech.synthesize = fail
    reply = await run.say("long", "test")
    await asyncio.wait_for(run.terminated.wait(), 2)
    events = (await run.events(0, 0))["events"]
    errors = [event for event in events if event["kind"].endswith("_error")]
    assert [event["kind"] for event in errors] == ["synthesis_error", "provider_error"]
    assert errors[0]["value"] == {
        "utterance_id": reply["utterance_id"],
        "reason": "timeout" if timeout else "empty_audio",
    }
    assert not run.peer.said


@pytest.mark.parametrize(
    "line,reason",
    [
        ('["audio_part","YWI="]', "provider_failure"),
        ('["audio","YQ=="]', "invalid_pcm"),
        ('["synthesis_error","empty_audio"]', "empty_audio"),
    ],
)
async def test_worker_exit_during_speech(scenario, tmp_path, line, reason):
    from call_probe.speech import Speech as Worker

    runner = tmp_path / "runner"
    runner.write_text(f"""#!/bin/sh
read line
echo '["ready",null]'
read line
echo '{line}'
""")
    runner.chmod(0o700)
    run, _ = scenario
    run.speech = Worker(str(runner))
    await run.start("open")
    uid = (await run.say("long", "test"))["utterance_id"]
    await asyncio.wait_for(run.terminated.wait(), 2)
    events = (await run.events(0, 0))["events"]
    assert [
        (e["kind"], e["value"]) for e in events if e["kind"].endswith("_error")
    ] == [
        ("synthesis_error", {"utterance_id": uid, "reason": reason}),
        ("provider_error", uid),
    ]
    assert not run.peer.said


async def test_report_includes_only_active_network_directions(scenario):
    from types import SimpleNamespace

    from call_probe.network import Impairment, Link

    run, _ = scenario
    await run.start("open")
    link = Link(Impairment(direction="reply", seed=41), "reply")
    run.peer.media = SimpleNamespace(links={"reply": link})
    report = await run.report()
    assert report["receiver"]["network"] == {"reply": link.report()}
    await run.close()


@pytest.mark.parametrize("route", ["clip", "denial", "shutdown"])
async def test_all_evidence_checks_invalidate_stale_permissions(scenario, route):
    run, _ = scenario
    await run.start("open")
    run.capture.enable(True)
    run.capture.add("sent", bytes(640), 16000)
    approved = {"recording": True, "evidence": {"recording": True, "stages": []}}
    report = await run.capture.compare_window(approved, 10)
    ref = report["clips"]["sent"]["id"]

    async def evidence():
        if route == "denial":
            raise ProbeError("grant denied")
        return {"recording": True, "evidence": {"recording": "false"}, "state": "ended"}

    run.api.evidence = evidence

    async def hangup():
        return "ending"

    run.api.hangup = hangup
    try:
        if route == "shutdown":
            await run.end("stop")
        else:
            with pytest.raises(ProbeError):
                await run.clip("sent", ref)
        assert not run.capture.enabled and not run.capture.local
    finally:
        await run.close()


async def test_optional_receiver_statistics_cannot_suppress_comparison(scenario):
    run, _ = scenario
    await run.start("open")
    run.capture.enable(True)
    run.capture.add("sent", bytes(640), 16000)

    async def evidence():
        return {"recording": True, "evidence": {"recording": True, "stages": []}}

    async def failed():
        raise OSError("private")

    run.api.evidence = evidence
    run.peer.inbound_stats = failed
    try:
        report = await run.report()
        assert "sent" in report["comparison"]["clips"]
        assert report["receiver"]["inbound_rtp"] is None
        run.api.evidence = failed
        await run.report()
        assert not run.capture.enabled and not run.capture.local
    finally:
        await run.close()
