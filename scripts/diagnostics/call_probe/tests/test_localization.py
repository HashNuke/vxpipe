"""Inject faults between fixed PCM stages using Open Speech Repository recordings."""

import wave
from pathlib import Path

import numpy as np
import pytest

from call_probe.analysis import Audio, locate


@pytest.fixture(scope="module")
def passages():
    folder = (
        Path(__file__).resolve().parents[4]
        / "apps/vxpipe_call_engine/test/fixtures/speech/acoustic_acceptance"
    )
    clips = {}
    for number in ("0010", "0030"):
        with wave.open(str(folder / f"OSR_us_000_{number}_8k.wav")) as audio:
            samples = np.frombuffer(audio.readframes(32000), dtype="<i2")
        clips[number] = Audio(samples, 8000).resample(16000)
    return clips


@pytest.mark.parametrize(
    "names,number,slot,end",
    [
        (("sent", "caller_rtp", "normalized_input", "native_accepted"), "0010", 61, 88),
        (
            (
                "provider_reply",
                "converted_reply",
                "egress_pcm",
                "egress_rtp",
                "sip_buffered",
                "playout",
            ),
            "0030",
            102,
            134,
        ),
    ],
)
@pytest.mark.parametrize(
    "fault", ["clean", "silence", "repeat", "late", "clipping", "rate", "cut", "tail"]
)
def test_damage_follows_first_affected_boundary(
    passages, names, number, slot, end, fault
):
    source = Audio(passages[number][: end * 320], 16000)
    changed = source.samples.copy()
    start = slot * 320
    if fault == "silence":
        changed[start : start + 960] = 0
    elif fault == "repeat":
        changed[start : start + 960] = np.tile(changed[start - 320 : start], 3)
    elif fault == "late":
        changed[start : start + 640] = np.roll(changed[start : start + 640], 320)
    elif fault == "clipping":
        changed[start : start + 960] = np.sign(changed[start : start + 960]) * 32767
    elif fault == "cut":
        changed = np.delete(changed, np.s_[start : start + 960])
    elif fault == "tail":
        changed = changed[:-960]
    modified = Audio(changed, 24000 if fault == "rate" else 16000)
    for index in range(1, len(names)):
        stages = {key: source if i < index else modified for i, key in enumerate(names)}
        result = locate(stages)
        if fault == "clean":
            assert result["status"] == "clean"
            continue
        assert result["first_change"] == list(names[index - 1 : index + 1])
        issue = result["comparisons"][index - 1]["issues"][0]
        if fault in ("late", "cut"):
            assert issue["kind"] == (
                "reordered" if fault == "late" else "missing_chunk"
            )
        if fault == "rate":
            assert issue["kind"] == "rate"
        else:
            expected = 20 * (end - 3 if fault == "tail" else slot)
            assert abs(issue["start_ms"] - expected) <= 20
