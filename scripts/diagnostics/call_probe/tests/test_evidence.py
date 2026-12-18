import base64

import numpy as np
import pytest

from call_probe.evidence import Evidence, decode


def packet(data, epoch=1, codec="s16le", rate=16000):
    return {
        "epoch": epoch,
        "codec": codec,
        "at_us": -20000,
        "rate": rate,
        "channels": 1,
        "data_b64": base64.b64encode(data).decode(),
    }


def test_approval_and_pairing():
    rng = np.random.default_rng(42)
    voice = rng.integers(-3000, 3000, 16000, dtype=np.int16)
    bad = voice.copy()
    bad[3200:4160] = 0
    data = {
        "recording": True,
        "evidence": {
            "recording": True,
            "stages": [
                {
                    "direction": "caller",
                    "stage": "normalized_input",
                    "windows": [packet(bad)],
                    "coverage": "observed",
                },
                {
                    "direction": "reply",
                    "stage": "egress_pcm",
                    "windows": [packet(voice)],
                    "coverage": "observed",
                },
            ],
        },
    }
    record = Evidence()
    record.add("sent", voice.tobytes(), 16000)
    assert record.analyze(data)["status"] == "withheld"
    record.enable(True)
    record.add("sent", voice.tobytes(), 16000)
    record.add("playout", bad.tobytes(), 16000)
    result = record.analyze(data)
    assert result["caller"]["first_change"] == ["sent", "normalized_input"]
    assert result["reply"]["first_change"] == ["egress_pcm", "playout"]
    assert result["reply"]["comparisons"][0]["issues"][0]["start_ms"] == 200
    assert "data_b64" not in str(result)
    assert result["clips"]["sent"]["duration_ms"] == 1000
    assert result["held_input_frames"] == 0
    assert record.clip("sent", result["clips"]["sent"]["id"]).rate == 16000
    data["recording"] = False
    assert record.analyze(data)["status"] == "withheld"
    assert not record.local


def test_codec_and_split_sources():
    assert (
        decode([packet(b"\xff" * 160, codec="pcmu", rate=8000)]).samples.tolist()
        == [0] * 160
    )
    assert decode([packet(b"\0" * 640), packet(b"\0" * 640, epoch=2)]) is None


def test_packet_gap_or_reordering_prevents_splicing():
    start = packet(bytes(640)) | {
        "sequence": 65535,
        "timestamp": 4294966976,
        "samples": 320,
    }
    following = start | {"sequence": 0, "timestamp": 0}
    assert decode([start, following]) is not None
    assert decode([start, following | {"sequence": 1}]) is None
    assert decode([start, following | {"timestamp": 320}]) is None


@pytest.mark.parametrize("clock_rate", [2000, 8000, 16000, 48000])
def test_pcm_continuity_uses_the_timestamp_clock_even_after_wrap(clock_rate):
    start = packet(bytes(640)) | {
        "clock_rate": clock_rate,
        "samples": 320,
        "sequence": 65535,
        "timestamp": (1 << 32) - 20,
    }
    following = start | {
        "sequence": 65536,
        "timestamp": start["timestamp"] + clock_rate // 50,
    }
    assert len(decode([start, following]).samples) == 640
    wrapped = following | {
        "sequence": 0,
        "timestamp": following["timestamp"] % (1 << 32),
    }
    assert len(decode([start, wrapped]).samples) == 640
    assert decode([start, wrapped | {"timestamp": wrapped["timestamp"] + 1}]) is None
    assert decode([start, wrapped | {"clock_rate": 24000}]) is None


def reply_report(voice, converted, *, epoch=1, status="active", window=10):
    evidence = Evidence()
    evidence.enable(True)
    stages = [
        {"stage": "provider_reply", "windows": [packet(voice)], "coverage": "observed"},
        {
            "stage": "converted_reply",
            "windows": [packet(converted, epoch)],
            "coverage": "observed",
        },
    ]
    return evidence.analyze(
        {
            "recording": True,
            "evidence": {"recording": True, "status": status, "stages": stages},
        },
        window=window,
    )


def test_active_windows_are_not_proof_of_truncation():
    voice = np.random.default_rng(42).integers(-3000, 3000, 16000, dtype=np.int16)
    live = reply_report(voice, voice[:-1600])["reply"]
    assert live["first_change"] is None
    assert live["status"] == "inconclusive"
    assert live["comparisons"][0]["issues"] == []
    sealed = reply_report(voice, voice[:-1600], status="finished")["reply"]
    assert sealed["comparisons"][0]["issues"][0]["kind"] == "truncation"


def test_do_not_align_different_epochs_even_if_each_stage_has_only_one():
    voice = np.random.default_rng(42).integers(-3000, 3000, 16000, dtype=np.int16)
    damaged = voice.copy()
    damaged[3200:4160] = 0
    reply = reply_report(voice, damaged, epoch=2)["reply"]
    assert reply["status"] == "inconclusive"
    assert reply["first_change"] is None
    assert reply["comparisons"] == []


def test_burst_provider_samples_cannot_exceed_requested_window():
    voice = np.random.default_rng(42).integers(-3000, 3000, 24000, dtype=np.int16)
    report = reply_report(voice, voice, window=1)
    assert report["clips"]["provider_reply"]["duration_ms"] == 1000


@pytest.mark.parametrize("reason", ["excluded", "observer_dropped"])
def test_untimed_provider_chunks_do_not_cross_a_capture_gap(reason):
    head = packet(bytes(640)) | {"segment": 0}
    tail = packet(bytes(640)) | {"segment": 1}
    packets = [head, tail, tail]
    assert decode(packets) is None
    stage = {
        "stage": "provider_reply",
        "windows": packets,
        "coverage": "partial",
        reason: 1,
        "frames": 3,
    }
    evidence = Evidence()
    evidence.enable(True)
    report = evidence.analyze(
        {"recording": True, "evidence": {"recording": True, "stages": [stage]}}
    )
    assert report["stages"]["provider_reply"][reason] == 1
    assert report["clips"]["provider_reply"]["duration_ms"] == 40


@pytest.mark.parametrize("held,frames,excluded", [(1, 0, 0), (0, 2, 0), (0, 0, 1)])
def test_parallel_transcription_cannot_fill_a_missing_native_stage(
    held, frames, excluded
):
    evidence = Evidence()
    evidence.enable(True)
    samples = np.random.default_rng(42).integers(-3000, 3000, 16000, dtype=np.int16)
    stages = [
        {"stage": stage, "coverage": "observed", "windows": [packet(samples)]}
        for stage in ("normalized_input", "stt_accepted")
    ]
    stages.append(
        {
            "stage": "native_accepted",
            "frames": frames,
            "excluded": excluded,
            "coverage": "unavailable",
            "windows": [],
        }
    )
    capture = {"recording": True, "held_input_frames": held, "stages": stages}
    result = evidence.analyze({"recording": True, "evidence": capture})
    assert "native_accepted" in result["caller"]["missing"]
    assert result["caller"]["comparisons"] == []


@pytest.mark.asyncio
async def test_paused_capture_releases_evidence_without_another_report(monkeypatch):
    import asyncio
    from types import SimpleNamespace

    from call_probe import evidence

    loop = asyncio.get_running_loop()
    now = 20.0
    pending = []

    def schedule(delay, callback):
        record = [now + delay, callback]
        pending.append(record)
        return SimpleNamespace(cancel=lambda: pending.remove(record))

    monkeypatch.setattr(evidence, "time", SimpleNamespace(monotonic=lambda: now))
    monkeypatch.setattr(loop, "call_later", schedule)
    capture = Evidence()
    capture.enable(True)
    capture.add("sent", bytes(640), 16000)
    now += 2
    capture.add("sent", bytes(640), 16000)
    report = {"recording": True, "evidence": {"recording": True, "stages": []}}
    result = capture.analyze(report)
    ref = result["clips"]["sent"]["id"]
    assert len(pending) == 1
    now, expire = pending.pop()
    expire()
    assert now == 30 and len(capture.local["sent"]) == 1
    assert capture.clip("sent", ref) is not None
    now, expire = pending.pop()
    expire()
    assert now == 32 and not capture.local and not capture._clips and not pending
    capture.add("sent", bytes(640), 16000)
    capture.enable(False)
    assert not pending


@pytest.mark.asyncio
async def test_withdrawal_during_analysis_does_not_restore_clips(monkeypatch):
    import asyncio

    capture = Evidence()
    capture.enable(True)
    capture.add("sent", bytes(640), 16000)

    async def finish_late(analyze, *args):
        result = analyze(*args)
        assert result["clips"]
        capture.enable(False)
        return result

    monkeypatch.setattr(asyncio, "to_thread", finish_late)
    report = {"recording": True, "evidence": {"recording": True, "stages": []}}
    assert await capture.compare_window(report, 10) == {"status": "withheld"}
    assert not capture._clips and not capture.local


@pytest.mark.asyncio
async def test_denial_clears_live_windows_before_any_offload(monkeypatch):
    import asyncio

    capture = Evidence()
    capture.enable(True)
    capture.add("sent", bytes(640), 16000)

    async def forbidden(*args):
        pytest.fail("denied samples reached the worker")

    monkeypatch.setattr(asyncio, "to_thread", forbidden)
    assert await capture.compare_window({"recording": False}, 10) == {
        "status": "withheld"
    }
    assert not capture.local and not capture.enabled and capture.timer is None


@pytest.mark.parametrize(
    "path,local,remote",
    [("caller", "sent", "native_accepted"), ("reply", "playout", "provider_reply")],
)
@pytest.mark.parametrize("segment", [None, 0, 1])
def test_only_current_segment_can_measure_overlap_after_exclusion(
    path, local, remote, segment
):
    samples = np.random.default_rng(42).integers(-3000, 3000, 16000, dtype=np.int16)
    evidence = Evidence()
    evidence.enable(True)
    evidence.add(local, samples.tobytes(), 16000)
    frame = packet(samples)
    if segment is not None:
        frame["segment"] = segment
    stage = {"stage": remote, "coverage": "partial", "excluded": 1, "windows": [frame]}
    capture = {
        "recording": True,
        "stages": [stage],
        "held_input_frames": int(path == "caller"),
    }
    result = evidence.analyze({"recording": True, "evidence": capture})[path][
        "end_to_end"
    ]
    assert result["status"] == "inconclusive"
    if segment == 1:
        assert result["overlap"]["duration_ms"] == 1000
        assert result["similarity"] == 1
        assert result["reason"] == "partial_coverage"
        assert result["issues"] == []
    else:
        assert "similarity" not in result


def test_sip_gap_measures_one_contiguous_run_without_splicing_or_passing():
    samples = np.random.default_rng(42).integers(-3000, 3000, 16000, dtype=np.int16)
    packets = [
        packet(samples[i * 320 : (i + 1) * 320])
        | {
            "samples": 320,
            "timestamp": i * 160,
            "clock_rate": 8000,
            "sequence": i,
            "at_us": i * 20000,
        }
        for i in range(50)
        if i not in (15, 16, 17)
    ]
    evidence = Evidence(sip=True)
    evidence.enable(True)
    evidence.add("sent", samples.tobytes(), 16000)
    stage = {"stage": "stt_accepted", "coverage": "observed", "windows": packets}
    capture = {"recording": True, "stages": [stage]}
    result = evidence.analyze({"recording": True, "evidence": capture})
    assert result["stages"]["stt_accepted"]["discontinuities"] == 1
    assert result["stages"]["stt_accepted"]["retained_frames"] == 32
    assert result["stages"]["stt_accepted"]["coverage"] == "partial"
    assert result["clips"]["stt_accepted"]["duration_ms"] == 640
    match = result["caller"]["end_to_end"]
    assert match["status"] == "inconclusive"
    assert match["overlap"]["source_start_ms"] == pytest.approx(360, abs=1)
    assert match["similarity"] > 0.99
    assert match["issues"] == []


@pytest.mark.parametrize(
    "bad",
    [
        {"clock_rate": None},
        {"rate": "16000"},
        {"codec": None},
        {"sequence": "bad"},
        {"epoch": []},
        {"rate": 2**40},
        {"at_us": None},
        {"samples": 319, "clock_rate": 8000},
        {"sequence": None},
    ],
)
def test_bad_stream_metadata_does_not_break_other_stages(bad):
    evidence = Evidence(sip=True)
    evidence.enable(True)
    frame = packet(bytes(640)) | {"samples": 320, "timestamp": 0, "sequence": 0}
    stages = [
        {
            "stage": "stt_accepted",
            "coverage": "observed",
            "windows": [frame, frame | bad, frame | bad],
        },
        {"stage": "provider_reply", "coverage": "observed", "windows": [frame]},
    ]
    report = evidence.analyze(
        {"recording": True, "evidence": {"recording": True, "stages": stages}}
    )
    assert report["clips"]["provider_reply"]["duration_ms"] == 20
    assert "stt_accepted" not in report["clips"]


def test_corrupt_encoded_frame_does_not_invent_an_epoch_change():
    evidence = Evidence(sip=True)
    evidence.enable(True)
    stage = {
        "stage": "stt_accepted",
        "coverage": "observed",
        "windows": [packet(bytes(640)) | {"data_b64": "!"}],
    }
    result = evidence.analyze(
        {"recording": True, "evidence": {"recording": True, "stages": [stage]}}
    )
    assert result["caller"].get("reason") != "mixed_epochs"
    assert result["stages"]["stt_accepted"]["epochs"] == 1
    assert "stt_accepted" in result["caller"]["missing"]


def test_equal_length_runs_retain_the_earliest_audio():
    evidence = Evidence(sip=True)
    evidence.enable(True)
    frame = packet(bytes(640)) | {"samples": 320}
    stage = {
        "stage": "stt_accepted",
        "coverage": "observed",
        "windows": [frame | {"sequence": i, "at_us": i * 20000} for i in (0, 1, 3, 4)],
    }
    result = evidence.analyze(
        {"recording": True, "evidence": {"recording": True, "stages": [stage]}}
    )
    assert result["stages"]["stt_accepted"]["first_us"] == 0
    assert result["stages"]["stt_accepted"]["retained_frames"] == 2


def test_malformed_native_stage_does_not_switch_to_parallel_transcription():
    evidence = Evidence(sip=True)
    evidence.enable(True)
    stage = {
        "stage": "native_accepted",
        "coverage": "observed",
        "windows": [packet(bytes(640)) | {"data_b64": "!"}],
    }
    result = evidence.analyze(
        {"recording": True, "evidence": {"recording": True, "stages": [stage]}}
    )
    assert "native_accepted" in result["caller"]["missing"]


def test_g722_evidence_needs_stream_start_and_contiguous_clock():
    frames = [
        packet(bytes(160), codec="g722")
        | {
            "samples": 320,
            "clock_rate": 8000,
            "timestamp": 160 * i,
            "sequence": i,
            "stream_start": i == 0,
        }
        for i in range(3)
    ]
    assert decode(frames).samples.size == 960
    assert decode(frames[1:]) is None
    assert decode(frames[::2]) is None
    assert decode([frames[0] | {"clock_rate": 16000}]) is None
    assert decode([frames[0] | {"samples": 160}]) is None
