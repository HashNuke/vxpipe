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
        if self.turn == 3:
            return {
                "events": [
                    {"kind": "speech_finished", "value": "question"},
                    {"kind": "listener_final", "value": "reply"},
                ],
                "next_cursor": 4,
            }
        return {
            "events": [{"kind": "listener_final", "value": "hello"}],
            "next_cursor": self.turn,
        }

    async def say(self, rid, text):
        assert self.turn == 1 and text
        return {"utterance_id": "question"}

    async def end(self, rid):
        self.stopped = True
        return {"state": "ended"}

    async def close(self):
        self.stopped = True


async def test_live_check_requires_an_independent_greeting_and_reply():
    run = Run()
    await smoke(run)
    assert run.stopped and run.turn == 3

    async def silence(cursor, ms):
        return {"events": [{"kind": "end", "value": None}], "next_cursor": 1}

    run = Run()
    run.events = silence
    with pytest.raises(RuntimeError):
        await smoke(run)
    assert run.stopped


async def test_a_split_greeting_cannot_pass_before_the_question_finishes():
    run = Run()
    batches = iter(
        [
            [{"kind": "listener_final", "value": "Welcome"}],
            [
                {"kind": "speech_finished", "value": "other"},
                {"kind": "listener_final", "value": "to the library"},
                {"kind": "speech_finished", "value": "question"},
            ],
            [{"kind": "end", "value": None}],
        ]
    )

    async def events(cursor, ms):
        run.turn += 1
        batch = next(batches)
        return {"events": batch, "next_cursor": cursor + len(batch)}

    run.events = events
    with pytest.raises(RuntimeError, match="ended early"):
        await smoke(run)
    assert run.stopped
