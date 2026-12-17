import pytest

from call_probe.live import smoke


class Run:
    name = "fixture"

    def __init__(self):
        self.stopped = False
        self.turn = 0

    async def start(self, rid):
        return {"state": "ready"}

    async def events(self, cursor, ms):
        self.turn += 1
        return {
            "events": [{"kind": "listener_final", "value": "hello"}],
            "next_cursor": self.turn,
        }

    async def say(self, rid, text):
        assert self.turn == 1 and text

    async def end(self, rid):
        self.stopped = True
        return {"state": "ended"}

    async def close(self):
        self.stopped = True


async def test_live_check_requires_an_independent_greeting_and_reply():
    run = Run()
    await smoke(run)
    assert run.stopped and run.turn == 2

    async def silence(cursor, ms):
        return {"events": [{"kind": "end", "value": None}], "next_cursor": 1}

    run = Run()
    run.events = silence
    with pytest.raises(RuntimeError):
        await smoke(run)
    assert run.stopped
