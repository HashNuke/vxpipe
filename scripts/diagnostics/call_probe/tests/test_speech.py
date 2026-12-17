import base64
from types import SimpleNamespace

from call_probe.speech import Speech
from call_probe.worker import Provider


async def test_official_sdk_uses_separate_tts_and_playout_transcription():
    events = []

    class Client:
        def __init__(self):
            self.speech_to_text = SimpleNamespace(realtime=self)
            self.text_to_speech = self
            self.handlers = {}

        async def connect(self, options):
            assert options["model_id"] == "scribe_v2_realtime"
            return self

        def on(self, event, fn):
            self.handlers[event.value] = fn

        async def send(self, data):
            assert base64.b64decode(data["audio_base_64"]) == bytes(640)
            self.handlers["committed_transcript"](
                {"text": "listener heard this", "other": "private"}
            )

        async def stream(self, **kwargs):
            assert kwargs["voice_id"] == "voice"
            assert kwargs["model_id"] == "eleven_flash_v2_5"
            assert kwargs["output_format"] == "pcm_24000"
            yield bytes(480)
            yield bytes(480)

        async def close(self):
            pass

    p = Provider(Client(), lambda *args: events.append(args))
    await p.start("voice")
    assert len(await p.synthesize("hello")) == 1920
    assert events == []
    await p.listen(bytes(640))
    assert events == [("listener_final", "listener heard this")]
    await p.close()


async def test_worker_does_not_inherit_qa_or_provider_credentials(
    monkeypatch, tmp_path
):
    runner = tmp_path / "runner"
    runner.write_text("""#!/bin/sh
test -z "$VXPIPE_QA_API_KEY$ELEVENLABS_API_KEY" || exit 3
read line
echo '["ready",null]'
read line
echo '["audio","YWI="]'
read line
""")
    runner.chmod(0o700)
    monkeypatch.setenv("VXPIPE_QA_API_KEY", "private")
    monkeypatch.setenv("ELEVENLABS_API_KEY", "private")
    worker = Speech(str(runner))
    await worker.start("voice", lambda *_: None)
    assert await worker.synthesize("test") == b"ab"
    await worker.close()
    assert worker.child.returncode is not None
