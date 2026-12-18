import numpy as np
import pytest

from call_probe.analysis import Audio, compare, locate


@pytest.fixture
def speech():
    rng = np.random.default_rng(42)
    return rng.integers(-5000, 5000, 16000, dtype=np.int16)


def test_lag_preserves_repeated_frames_and_dropouts(speech):
    impaired = speech.copy()
    impaired[3200:4160] = 0
    impaired[9600:10560] = np.tile(impaired[9280:9600], 3)
    result = compare(Audio(speech, 16000), Audio(np.pad(impaired, (800, 0)), 16000))
    assert result["lag_ms"] == 50
    assert result["issues"] == [
        {"kind": "dropout", "start_ms": 200, "end_ms": 260},
        {"kind": "repeat", "start_ms": 600, "end_ms": 660},
    ]


@pytest.mark.parametrize("continuous_source", [True, False])
def test_match_common_speech_across_several_seconds_of_silence(
    speech, continuous_source
):
    damaged = speech.copy()
    damaged[3200:4160] = 0
    lead = 3 * 16000
    x = np.pad(speech, (lead, 0)) if continuous_source else speech
    y = damaged if continuous_source else np.pad(damaged, (lead, 16000))
    result = compare(Audio(x, 16000), Audio(y, 16000))
    start = 3000 if continuous_source else 0
    assert result["status"] == "changed"
    assert result["overlap"] == {
        "source_start_ms": start,
        "output_start_ms": 3000 - start,
        "duration_ms": 1000,
    }
    assert result["issues"] == [
        {"kind": "dropout", "start_ms": start + 200, "end_ms": start + 260}
    ]


def test_equally_plausible_speech_matches_are_not_localized(speech):
    repeated = np.concatenate((speech, np.zeros_like(speech), speech))
    result = compare(Audio(speech, 16000), Audio(repeated, 16000))
    assert result["status"] == "inconclusive"
    assert result["reason"] == "ambiguous_alignment"
    assert result["issues"] == []


def test_silence_around_a_burst_is_not_missing_audio(speech):
    burst = np.pad(speech, (3200, 0))
    continuous = np.pad(burst, (48000, 48000))
    result = compare(Audio(continuous, 16000), Audio(burst, 16000))
    assert result["status"] == "clean"
    assert result["overlap"]["duration_ms"] == 1200
    assert result["issues"] == []


def test_localizes_first_change_across_stages_and_keeps_gaps(speech):
    source = Audio(speech, 16000)
    bad = speech.copy()
    bad[640:960] = 0
    stages = {
        "source": source,
        "sent": source,
        "received": None,
        "playout": Audio(bad, 16000),
    }
    result = locate(stages)
    assert result["first_change"] == ["sent", "playout"]
    assert result["missing"] == ["received"]
    assert result["status"] == "partial"
    assert locate({"source": source, "output": source})["status"] == "clean"
    assert locate({"source": None, "playout": source})["status"] == "inconclusive"


def test_silence_cannot_establish_alignment():
    empty = Audio(np.zeros(16000, dtype=np.int16), 16000)
    assert compare(empty, empty)["status"] == "inconclusive"


@pytest.mark.parametrize("kind", ["clipping", "byte_order", "truncation", "rate"])
def test_damage_even_when_transcript_matches(speech, kind):
    damaged = {
        "clipping": np.clip(speech.astype(float) * 12, -32768, 32767).astype(np.int16),
        "byte_order": speech.byteswap(),
        "truncation": speech[:-1600],
        "rate": speech,
    }[kind]
    result = compare(
        Audio(speech, 16000), Audio(damaged, 8000 if kind == "rate" else 16000)
    )
    assert kind in [issue["kind"] for issue in result["issues"]]


def test_prefix_loss_and_edit_inside_speech(speech):
    source = Audio(speech, 16000)
    assert compare(source, Audio(speech[1600:], 16000))["issues"][0] == {
        "kind": "truncation",
        "start_ms": 0,
        "end_ms": 100,
    }
    cut = np.delete(speech, np.s_[3200:4160])
    assert compare(source, Audio(cut, 16000))["issues"] == [
        {"kind": "missing_chunk", "start_ms": 200, "end_ms": 260}
    ]
    cut[-1] += 1
    assert compare(source, Audio(cut, 16000))["status"] == "inconclusive"


def test_quiet_dropout_level_and_noise(speech):
    quiet = speech // 15
    output = quiet.copy()
    output[3200:4160] = 0
    assert (
        compare(Audio(quiet, 16000), Audio(output, 16000))["issues"][0]["kind"]
        == "dropout"
    )
    assert (
        compare(Audio(speech, 16000), Audio(speech // 10, 16000))["issues"][0]["kind"]
        == "level"
    )
    assert (
        compare(Audio(output, 16000), Audio(quiet, 16000))["issues"][0]["kind"]
        == "unexpected_audio"
    )


def test_envelope_preserved_under_codec_noise_and_drift(speech):
    t = np.arange(len(speech))
    sped = np.interp(t * 1.003, t, speech).astype(np.int16)
    result = compare(Audio(speech, 16000), Audio(sped, 16000))
    assert result["issues"][0]["kind"] == "drift"
    assert result["issues"][0]["ppm"] == pytest.approx(-3000, abs=150)


def test_human_speech_codec_control():
    import wave
    from pathlib import Path

    # Open Speech Repository, see the repository fixture attribution.
    fixture = (
        Path(__file__).resolve().parents[4]
        / "apps/vxpipe_call_engine/test/fixtures/speech/acoustic_acceptance/OSR_us_000_0010_8k.wav"
    )
    if not fixture.exists():
        pytest.skip("optional repository reference")
    with wave.open(str(fixture)) as src:
        pcm = np.frombuffer(src.readframes(32000), dtype="<i2")
    reference = Audio(pcm, 8000)
    # Block DC removal approximates the difference between source and voice-band audio.
    frames = pcm.reshape((-1, 160)).astype(float)
    filtered = (frames - frames.mean(axis=1, keepdims=True)).astype(np.int16).flatten()
    assert compare(reference, Audio(filtered, 8000))["status"] == "clean"


def test_narrowband_baseline_preserves_sibilants_and_detects_real_loss(speech):
    # A 6 kHz consonant has no representation on an 8 kHz phone line.
    samples = (speech.astype(float) / 3).astype(np.int16)
    samples[3200:4160] += (6000 * np.sin(np.arange(960) * 0.75 * np.pi)).astype(
        np.int16
    )
    source = Audio(samples, 16000)
    phone = source.resample(8000).copy()
    assert compare(source, Audio(phone, 8000))["issues"] == []
    phone[4800:5280] = 0
    assert compare(source, Audio(phone, 8000))["issues"] == [
        {"kind": "dropout", "start_ms": 600, "end_ms": 660}
    ]


def test_observed_all_zero_output_is_distinct_from_missing_frames(speech):
    source = Audio(speech, 16000)
    silence = Audio(np.zeros_like(speech), 16000)
    missing = Audio(speech[:0], 16000)
    result = compare(source, silence)
    assert result == {
        "status": "inconclusive",
        "issues": [],
        "reason": "observed_silent_output",
    }
    assert compare(source, missing).get("reason") != "observed_silent_output"
    assert compare(silence, silence).get("reason") != "observed_silent_output"


@pytest.mark.parametrize(
    "rate,target", [(8000, 16000), (24000, 8000), (48000, 16000), (44100, 16000)]
)
def test_comparison_resampling_keeps_last_frame_without_spawning_tools(
    monkeypatch, rate, target
):
    import subprocess

    def forbidden(*args, **kwargs):
        pytest.fail("live comparisons must not spawn a process for each conversion")

    monkeypatch.setattr(subprocess, "run", forbidden)
    raw = np.zeros(rate, dtype=np.int16)
    raw[-rate // 50 :] = 1200
    converted = Audio(raw, rate).resample(target)
    assert len(converted) == target
    assert np.allclose(converted[-target // 100 :], 1200, atol=2)
    assert not Audio(raw[:0], rate).resample(target).size


def test_sip_upper_band_uses_aligned_signal_and_shared_band_gain(speech):
    source = Audio(speech, 16000)

    def measure(samples):
        stages = {"sent": source, "normalized_input": Audio(samples, 16000)}
        return locate(stages, sip=True)["comparisons"][0]["upper_band"]

    good = measure(np.pad(speech // 2, (640, 0)))
    assert good["status"] == "retained"
    assert abs(good["relative_db"]) < 0.1
    phone = Audio(source.resample(8000), 8000).resample(16000)
    loss = measure(phone)
    assert loss["status"] == "attenuated"
    assert loss["relative_db"] < -15
    weak = Audio(phone, 16000)
    result = locate({"sent": weak, "playout": weak}, sip=True)
    assert result["comparisons"][0]["upper_band"]["status"] == "inconclusive"
    noisy = phone + (speech - phone)[::-1]
    assert measure(noisy)["status"] == "inconclusive"
