"""Private ElevenLabs worker. Stdout is exclusively a bounded local protocol."""

import asyncio
import base64
import json
import os
import sys
from contextlib import aclosing

import av
import httpx
import numpy as np
from elevenlabs.client import AsyncElevenLabs
from elevenlabs.realtime import AudioFormat, CommitStrategy, RealtimeEvents

from .speech import MAX_SPEECH_BYTES


def upsample(pcm):
    # Keep one filter across every chunk and drain its delayed tail once.
    resampler = av.AudioResampler(format="s16", layout="mono", rate=48000)
    out = bytearray()
    for pos in range(0, len(pcm), 48000):
        samples = np.frombuffer(pcm[pos : pos + 48000], dtype="<i2")
        frame = av.AudioFrame.from_ndarray(
            samples[None, :], format="s16", layout="mono"
        )
        frame.sample_rate = 24000
        for converted in resampler.resample(frame):
            out.extend(converted.to_ndarray().tobytes())
    for converted in resampler.resample(None):
        out.extend(converted.to_ndarray().tobytes())
    if not out:
        raise ValueError("invalid_pcm")
    return bytes(out)


class Provider:
    def __init__(self, client, emit):
        self.client = client
        self.emit = emit
        self.closed = False

    async def start(self, voice):
        self.voice = voice
        self.realtime = await self.client.speech_to_text.realtime.connect(
            {
                "model_id": "scribe_v2_realtime",
                "audio_format": AudioFormat.PCM_16000,
                "sample_rate": 16000,
                "commit_strategy": CommitStrategy.VAD,
            }
        )
        for event, name in [
            (RealtimeEvents.PARTIAL_TRANSCRIPT, "listener_partial"),
            (RealtimeEvents.COMMITTED_TRANSCRIPT, "listener_final"),
        ]:
            self.realtime.on(
                event,
                lambda value, label=name: self.emit(
                    label, str(value.get("text", ""))[:2000]
                ),
            )

        def failed(*args):
            if not self.closed:
                self.emit("provider_error", None)

        self.realtime.on(RealtimeEvents.ERROR, failed)
        self.realtime.on(RealtimeEvents.CLOSE, failed)

    async def listen(self, pcm):
        if len(pcm) != 640:
            raise ValueError()
        await self.realtime.send(
            {"audio_base_64": base64.b64encode(pcm).decode(), "sample_rate": 16000}
        )

    async def synthesize(self, text):
        if not 0 < len(text) <= 300:
            raise ValueError("invalid_text")
        pcm = bytearray()
        overflow = False
        try:
            async with aclosing(
                self.client.text_to_speech.stream(
                    text=text,
                    voice_id=self.voice,
                    model_id="eleven_flash_v2_5",
                    output_format="pcm_24000",
                )
            ) as stream:
                async for chunk in stream:
                    if len(pcm) + len(chunk) > MAX_SPEECH_BYTES // 2:
                        overflow = True
                        break
                    pcm.extend(chunk)
        except (TimeoutError, httpx.TimeoutException):
            raise ValueError("timeout") from None
        except Exception:  # noqa: BLE001 - never forward SDK messages to the caller
            raise ValueError("provider_failure") from None
        if overflow:
            raise ValueError("duration_limit")
        if not pcm:
            raise ValueError("empty_audio")
        if len(pcm) % 2:
            raise ValueError("invalid_pcm")
        try:
            return await asyncio.to_thread(upsample, pcm)
        except (ValueError, av.error.FFmpegError):
            raise ValueError("invalid_pcm") from None

    async def close(self):
        self.closed = True
        await self.realtime.close()


async def main():
    output = sys.stdout
    sys.stdout = sys.stderr

    def emit(kind, payload):
        print(json.dumps([kind, payload]), file=output, flush=True)

    provider = Provider(
        AsyncElevenLabs(api_key=os.environ.pop("ELEVENLABS_API_KEY")), emit
    )
    reader = asyncio.StreamReader(limit=4096)
    await asyncio.get_running_loop().connect_read_pipe(
        lambda: asyncio.StreamReaderProtocol(reader), sys.stdin.buffer
    )
    kind, voice = json.loads(await reader.readline())
    if kind != "start":
        raise ValueError()
    await provider.start(voice)
    emit("ready", None)

    async def say(text):
        try:
            pcm = await provider.synthesize(text)
        except ValueError as exc:
            emit("synthesis_error", str(exc))
            return
        for offset in range(0, len(pcm), 96000):
            part = pcm[offset : offset + 96000]
            emit(
                "audio" if offset + len(part) == len(pcm) else "audio_part",
                base64.b64encode(part).decode(),
            )

    try:
        async with asyncio.TaskGroup() as jobs:
            synthesis = None
            budget = 4000
            while line := await reader.readline():
                kind, value = json.loads(line)
                if kind == "listen":
                    await provider.listen(base64.b64decode(value, validate=True))
                elif (
                    kind == "say"
                    and (synthesis is None or synthesis.done())
                    and len(value) <= budget
                ):
                    budget -= len(value)
                    synthesis = jobs.create_task(say(value))
                else:
                    raise ValueError()
            if synthesis:
                synthesis.cancel()
    finally:
        await provider.close()


if __name__ == "__main__":
    try:
        asyncio.run(asyncio.wait_for(main(), 185))
    except Exception:  # noqa: BLE001 - suppress sensitive worker and transport details
        raise SystemExit(1) from None
