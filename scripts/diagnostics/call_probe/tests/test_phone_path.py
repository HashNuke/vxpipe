import base64

import numpy as np
import pytest

from call_probe.analysis import Audio
from call_probe.evidence import Evidence


@pytest.mark.parametrize("direction", ["caller", "reply"])
@pytest.mark.parametrize("loss", [False, True])
def test_direct_comparison_uses_the_sip_passband_even_with_wideband_endpoints(
    direction, loss
):
    sample = np.random.default_rng(42).integers(-1600, 1600, 16000, dtype=np.int16)
    sample[3200:4160] += (6000 * np.sin(np.arange(960) * 0.75 * np.pi)).astype(np.int16)
    narrow = Audio(sample, 16000).resample(8000)
    if loss:
        narrow[4800:5280] = 0
    heard = Audio(narrow, 8000).resample(16000)
    capture = Evidence(sip=True)
    capture.enable(True)
    capture.add("sent", sample.tobytes(), 16000)
    if direction == "reply":
        capture.add("sip_buffered", narrow.tobytes(), 8000)
        capture.add("playout", heard.tobytes(), 16000)
    stages = []
    for name, signal in [("provider_reply", sample), ("stt_accepted", heard)]:
        stages.append(
            {
                "stage": name,
                "coverage": "observed",
                "windows": [
                    {
                        "codec": "s16le",
                        "at_us": 0,
                        "epoch": 1,
                        "rate": 16000,
                        "channels": 1,
                        "data_b64": base64.b64encode(signal.tobytes()).decode(),
                    }
                ],
            }
        )
    data = {"recording": True, "evidence": {"recording": True, "stages": stages}}
    path = capture.analyze(data)[direction]
    result = path["end_to_end"]
    if direction == "caller":
        assert path["comparisons"] == [result]
        assert bool(path["first_change"]) == loss
    assert result["status"] == ("changed" if loss else "clean")
    assert result["issues"] == (
        [{"kind": "dropout", "start_ms": 600, "end_ms": 660}] if loss else []
    )


def test_wideband_control_preserves_high_frequency_damage():
    rng = np.random.default_rng(42)
    raw = rng.integers(-1600, 1600, 16000, dtype=np.int16)
    changed = raw.copy()
    changed[3200:4160] += (6000 * np.sin(np.arange(960) * 0.75 * np.pi)).astype(
        np.int16
    )
    capture = Evidence()
    capture.enable(True)
    capture.add("sent", changed.tobytes(), 16000)
    capture.add("stt_accepted", raw.tobytes(), 16000)
    data = {"recording": True, "evidence": {"recording": True, "stages": []}}
    assert capture.analyze(data)["caller"]["end_to_end"]["status"] == "changed"


@pytest.mark.parametrize("issue", ["rate", "byte_order"])
def test_sip_preserves_raw_format_diagnosis(issue):
    signal = np.random.default_rng(42).integers(-1600, 1600, 16000, dtype=np.int16)
    capture = Evidence(sip=True)
    capture.enable(True)
    capture.add("sent", signal.tobytes(), 16000)
    if issue == "rate":
        capture.add("stt_accepted", signal.tobytes(), 24000)
    else:
        capture.add("stt_accepted", signal.byteswap().tobytes(), 16000)
    data = {"recording": True, "evidence": {"recording": True, "stages": []}}
    assert capture.analyze(data)["caller"]["end_to_end"]["issues"] == [{"kind": issue}]
