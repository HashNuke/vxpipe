from types import SimpleNamespace

import httpx
import numpy as np
import pytest

from call_probe.worker import Provider


@pytest.mark.asyncio
async def test_long_utterance_keeps_order_across_odd_chunk_boundaries():
    samples = np.repeat(np.array([1400, -1600, 1700], dtype="<i2"), 96000)

    async def stream(**kw):
        raw = samples.tobytes()
        for i in range(0, len(raw), 9001):
            yield raw[i : i + 9001]

    provider = Provider(
        SimpleNamespace(text_to_speech=SimpleNamespace(stream=stream)), None
    )
    provider.voice = "test"
    pcm = np.frombuffer(
        await provider.synthesize("Read the entire passage."), dtype="<i2"
    )
    assert len(pcm) == 576000
    assert np.allclose(pcm[::2], samples, atol=3)


@pytest.mark.parametrize(
    "response,reason",
    [
        (b"", "empty_audio"),
        (b"x", "invalid_pcm"),
        (bytes(960002), "duration_limit"),
        (TimeoutError(), "timeout"),
        (httpx.ReadTimeout("private"), "timeout"),
        (RuntimeError("secret"), "provider_failure"),
    ],
)
@pytest.mark.asyncio
async def test_synthesis_failure_is_classified_without_provider_data(response, reason):
    async def stream(**kw):
        if isinstance(response, Exception):
            raise response
        yield response

    provider = Provider(
        SimpleNamespace(text_to_speech=SimpleNamespace(stream=stream)), None
    )
    provider.voice = "test"
    with pytest.raises(ValueError, match=f"^{reason}$"):
        await provider.synthesize("Read this.")


@pytest.mark.asyncio
async def test_worker_streams_bounded_chunks_to_one_utterance(tmp_path):
    from call_probe.speech import Speech

    runner = tmp_path / "runner"
    runner.write_text("""#!/bin/sh
read line
echo '["ready",null]'
read line
echo '["audio_part","YWI="]'
echo '["audio","Y2Q="]'
read line
""")
    runner.chmod(0o700)
    worker = Speech(str(runner))
    try:
        await worker.start("voice", lambda *_: None)
        assert await worker.synthesize("test") == b"abcd"
    finally:
        await worker.close()


@pytest.mark.asyncio
async def test_exact_limit_and_stream_cleanup():
    closed = []

    async def stream(**kw):
        try:
            yield bytes(960000)
            if kw["text"] == "over":
                yield b"xx"
        finally:
            closed.append(kw["text"])

    provider = Provider(
        SimpleNamespace(text_to_speech=SimpleNamespace(stream=stream)), None
    )
    provider.voice = "test"
    assert len(await provider.synthesize("limit")) == 1920000
    with pytest.raises(ValueError, match="duration_limit"):
        await provider.synthesize("over")
    assert closed == ["limit", "over"]
    with pytest.raises(ValueError, match="invalid_text"):
        await provider.synthesize("")


@pytest.mark.asyncio
@pytest.mark.parametrize("reason", ["duration_limit", "unsafe upstream detail"])
async def test_speech_worker_error_allowlist(tmp_path, reason):
    from call_probe.api import ProbeError
    from call_probe.speech import Speech, SynthesisError

    runner = tmp_path / "runner"
    runner.write_text(f"""#!/bin/sh
read line
echo '["ready",null]'
read line
echo '["synthesis_error","{reason}"]'
read line
""")
    runner.chmod(0o700)
    worker = Speech(str(runner))
    try:
        await worker.start("voice", lambda *_: None)
        with pytest.raises(ProbeError) as error:
            await worker.synthesize("test")
        if reason == "duration_limit":
            assert isinstance(error.value, SynthesisError)
            assert str(error.value) == reason
        else:
            assert reason not in str(error.value)
    finally:
        await worker.close()
