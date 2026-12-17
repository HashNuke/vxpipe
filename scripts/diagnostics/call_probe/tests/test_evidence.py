import base64

import numpy as np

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
