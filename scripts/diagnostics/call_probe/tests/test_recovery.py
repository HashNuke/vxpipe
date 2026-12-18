"""Private receiver recovery on Open Speech Repository human reference audio."""

import wave
from pathlib import Path

import numpy as np
import pytest

from call_probe.recovery import bridge


def recording(number):
    directory = (
        Path(__file__).resolve().parents[4]
        / "apps/vxpipe_call_engine/test/fixtures/speech/acoustic_acceptance"
    )
    with wave.open(str(directory / f"OSR_us_000_{number}_8k.wav")) as audio:
        return np.frombuffer(audio.readframes(80000), dtype="<i2").reshape(-1, 160)


@pytest.mark.parametrize("number", ["0010", "0030"])
def test_one_missing_packet_has_shorter_voiced_gaps_without_replay(number):
    samples = recording(number)
    voiced = recovered = 0
    for before, reference, after in zip(
        samples, samples[1:], samples[2:], strict=False
    ):
        result = bridge(before, after)
        if result is None:
            continue
        assert result.shape == (160,) and result.dtype == np.int16
        assert not np.array_equal(result, before)
        assert not np.array_equal(result, after)
        assert np.max(np.abs(result.astype(float))) <= max(
            np.max(np.abs(t.astype(float))) for t in (before, after)
        )
        if np.std(reference) > 300:
            voiced += 1
            if np.std(result) > 100:
                recovered += 1
    assert recovered >= 25
    assert recovered >= voiced * 0.9


def test_silence_and_missing_context_cannot_trigger_replay():
    voice = recording("0010")[50]
    for missing in (None, np.zeros(160, dtype=np.int16)):
        assert bridge(missing, voice) is None
        assert bridge(voice, missing) is None


@pytest.mark.asyncio
@pytest.mark.parametrize(
    "enabled,missing,expected,marker,comfort",
    [
        (True, 1, 20, False, False),
        (False, 1, 0, False, False),
        (True, 3, 0, False, False),
        (True, 1, 0, True, False),
        (True, 1, 0, False, True),
    ],
)
async def test_real_pcmu_playout_preserves_raw_holes_and_only_bridges_single_losses(
    monkeypatch, enabled, missing, expected, marker, comfort
):
    import asyncio
    from types import SimpleNamespace

    import av
    from aiortc.rtp import RtpPacket

    from call_probe import sip_media

    monkeypatch.setattr(sip_media, "bind_pair", lambda _: (None, None))
    taps = []
    peer = SimpleNamespace(
        cfg=SimpleNamespace(bind=None, conceal=enabled),
        received=0,
        played=0,
        emit=lambda *_: None,
        output=asyncio.Queue(),
        tap=lambda *args: taps.append(args),
    )
    media = sip_media.Media(peer)
    media.receiver = SimpleNamespace(unprotect=lambda wire: wire)
    codec = av.CodecContext.create("pcm_mulaw", "w")
    codec.sample_rate = 8000
    codec.layout = "mono"
    codec.format = "s16"
    wire = []
    for i, chunk in enumerate(recording("0010")[26:34]):
        if 1 <= i <= missing:
            if comfort:
                wire.append(
                    RtpPacket(
                        sequence_number=0,
                        timestamp=160,
                        payload_type=13,
                        payload=b"\x00",
                    ).serialize()
                )
            continue
        pcm = av.AudioFrame.from_ndarray(chunk[None, :], format="s16", layout="mono")
        pcm.sample_rate = 8000
        payload = bytes(codec.encode(pcm)[0])
        wire.append(
            RtpPacket(
                sequence_number=(65535 + i) % 65536,
                timestamp=i * 160,
                payload=payload,
                marker=int(marker and i == 2),
            ).serialize()
        )

    async def read(*_):
        if not wire:
            raise StopAsyncIteration
        return wire.pop(0)

    async def tick(deadline):
        if media.next == 1280:
            raise StopAsyncIteration
        return deadline + 0.02

    monkeypatch.setattr(sip_media, "tick", tick)
    monkeypatch.setattr(asyncio.get_running_loop(), "sock_recv", read)
    with pytest.raises(StopAsyncIteration):
        await media.receive()
    with pytest.raises(StopAsyncIteration):
        await media.playout()
    raw = [data for stage, data, _ in taps if stage == "sip_buffered"]
    assert raw[1] == bytes(320)
    peer.output.get_nowait()
    played = np.frombuffer(peer.output.get_nowait(), "<i2")
    assert (np.std(played[40:-40]) > 100) == bool(expected)
    assert media.playback_report()["concealed_ms"] == expected
    assert media.playback_report()["empty_ms"] == 20 * missing


@pytest.mark.parametrize("start,end", [(60, 100), (0, 40)])
def test_silent_boundaries_cannot_replay_earlier_energy(start, end):
    frame = np.zeros(160, dtype=np.int16)
    frame[start:end] = 30000
    assert bridge(frame, frame[::-1]) is None
