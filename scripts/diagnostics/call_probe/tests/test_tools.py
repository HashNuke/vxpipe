import json

import pytest

from call_probe.api import ProbeError
from call_probe.tools import Tools, dispatch, mcp


async def test_stdio_tools_and_cli_share_one_session():
    class Fake:
        name = "lab"
        id = "exact"

        async def start(self, rid):
            return {"probe_id": self.id}

        async def events(self, cursor, ms):
            return {"next_cursor": cursor}

    tools = Tools(Fake())
    with pytest.raises(ProbeError):
        await tools.start("elsewhere", "id")
    assert await dispatch(
        tools, {"op": "start", "profile": "lab", "request_id": "r"}
    ) == {"probe_id": "exact"}
    with pytest.raises(ProbeError):
        await tools.events("other", 0, 10)
    with pytest.raises(ProbeError):
        await dispatch(tools, {"op": "__dict__"})
    server = mcp(tools)
    assert {t.name for t in await server.list_tools()} == {
        "start",
        "say",
        "end",
        "events",
        "report",
    }
    reply = await server.call_tool(
        "events", {"probe_id": "exact", "after_cursor": 42, "wait_ms": 10}
    )
    assert "next_cursor" in str(reply)


async def test_evidence_session_captures_only_on_grant():
    from call_probe.media import Microphone
    from call_probe.session import Session

    class Speech:
        async def listen(self, pcm):
            pass

    class Peer:
        def __init__(self, listener, emit):
            self.listener = listener
            self.mic = Microphone(emit)

    class API:
        call_id = "c"

        async def evidence(self):
            return {"recording": True, "evidence": {"recording": True, "stages": []}}

    run = Session("sample", API(), Speech(), Peer)
    await run.peer.listener(bytes(640))
    assert not run.capture.local
    run.capture.enable(True)
    await run.peer.mic.recv()
    await run.peer.listener(bytes(640))
    assert set(run.capture.local) == {"sent", "playout"}
    assert "comparison" in await run.report()
    assert "data_b64" not in json.dumps(await run.report())
