import base64
import itertools

import numpy as np
import pytest

from call_probe.evidence import Evidence


@pytest.mark.parametrize("stage", ["buffer", "playout"])
def test_distinguish_sip_delivery_from_playout(stage):
    rng = np.random.default_rng(42)
    a = rng.integers(-5000, 5000, 8000, dtype=np.int16)
    b = a.copy()
    b[1600:2080] = 0
    capture = Evidence()
    capture.enable(True)
    capture.add("sip_buffered", (b if stage == "buffer" else a).tobytes(), 8000)
    capture.add("playout", b.tobytes(), 8000)
    data = {
        "recording": True,
        "evidence": {
            "recording": True,
            "stages": [
                {
                    "stage": "egress_rtp",
                    "coverage": "observed",
                    "windows": [
                        {
                            "epoch": 1,
                            "codec": "s16le",
                            "at_us": 0,
                            "rate": 8000,
                            "channels": 1,
                            "data_b64": base64.b64encode(a.tobytes()).decode(),
                        }
                    ],
                }
            ],
        },
    }
    result = capture.analyze(data)["reply"]
    assert result["first_change"] == (
        ["egress_rtp", "sip_buffered"]
        if stage == "buffer"
        else ["sip_buffered", "playout"]
    )


@pytest.mark.parametrize(
    "direction,first,last",
    [("caller", "sent", "native_accepted"), ("reply", "provider_reply", "playout")],
)
def test_direct_comparison_keeps_partial_path_inconclusive(direction, first, last):
    signal = np.random.default_rng(42).integers(-5000, 5000, 8000, dtype=np.int16)
    capture = Evidence()
    capture.enable(True)
    capture.add(first, signal.tobytes(), 8000)
    capture.add(last, signal.tobytes(), 8000)
    data = {
        "recording": True,
        "evidence": {
            "recording": True,
            "stages": [
                {
                    "stage": "native_accepted",
                    "frames": 1,
                    "coverage": "observed",
                    "windows": [
                        {
                            "epoch": 1,
                            "codec": "s16le",
                            "at_us": 0,
                            "rate": 8000,
                            "channels": 1,
                            "data_b64": base64.b64encode(signal.tobytes()).decode(),
                        }
                    ],
                }
            ],
        },
    }
    result = capture.analyze(data)[direction]
    assert result["end_to_end"]["status"] == "clean"
    assert result["status"] == "partial"
    capture.local.pop(first)
    assert capture.analyze(data)[direction]["end_to_end"]["status"] == "inconclusive"


@pytest.mark.asyncio
async def test_buffer_tap_preserves_missing_slot_and_timestamp_order(monkeypatch):
    import asyncio
    from types import SimpleNamespace

    from call_probe import sip_media

    monkeypatch.setattr(sip_media, "bind_pair", lambda _: (None, None))
    taps = []
    peer = SimpleNamespace(
        cfg=SimpleNamespace(bind=None),
        tap=lambda *args: taps.append(args),
        played=0,
        emit=lambda *_: None,
        output=asyncio.Queue(),
    )
    media = sip_media.Media(peer)
    media.packets = {320: b"\x00" * 160, 0: b"\x80" * 160}
    media.first.set()
    media.next = 0

    async def tick(deadline):
        if media.next == 480:
            raise StopAsyncIteration
        return deadline + 0.02

    monkeypatch.setattr(sip_media, "tick", tick)
    with pytest.raises(StopAsyncIteration):
        await media.playout()
    assert [name for name, _, _ in taps] == ["sip_buffered"] * 3
    assert [int(np.sign(np.frombuffer(pcm, "<i2")[0])) for _, pcm, _ in taps] == [
        1,
        0,
        -1,
    ]


@pytest.mark.parametrize(
    "reason", ["partial", "excluded", "observer_dropped", "filtered_tail"]
)
def test_missing_source_coverage_prevents_clean_endpoint_verdict(reason):
    raw = (
        np.random.default_rng(42).integers(-5000, 5000, 8000, dtype=np.int16).tobytes()
    )
    capture = Evidence()
    capture.enable(True)
    capture.add("playout", raw, 8000)
    packet = {
        "epoch": 1,
        "codec": "s16le",
        "at_us": 0,
        "rate": 8000,
        "channels": 1,
        "data_b64": base64.b64encode(raw).decode(),
        "filtered_tail": reason == "filtered_tail",
    }
    source = {
        "stage": "provider_reply",
        "coverage": "partial",
        "windows": [packet],
        **({reason: 1} if reason != "partial" else {}),
    }
    data = {"recording": True, "evidence": {"recording": True, "stages": [source]}}
    result = capture.analyze(data)["reply"]
    assert result["end_to_end"]["status"] == "inconclusive"
    if reason == "partial":
        assert result["end_to_end"]["similarity"] == 1.0
        assert result["end_to_end"]["reason"] == "partial_coverage"
    else:
        assert "similarity" not in result["end_to_end"]


@pytest.mark.parametrize(
    "epoch,expected",
    [
        ({}, "inconclusive"),
        ({"epoch": None}, "inconclusive"),
        ({"epoch": 1}, "clean"),
        ({"epoch": 2}, "inconclusive"),
    ],
)
def test_direct_comparison_requires_known_consistent_epochs(epoch, expected):
    raw = (
        np.random.default_rng(42).integers(-5000, 5000, 8000, dtype=np.int16).tobytes()
    )
    capture = Evidence()
    capture.enable(True)
    capture.add("playout", raw, 8000)
    packet = {
        "codec": "s16le",
        "at_us": 0,
        "rate": 8000,
        "channels": 1,
        "data_b64": base64.b64encode(raw).decode(),
    }
    data = {
        "recording": True,
        "evidence": {
            "recording": True,
            "stages": [
                {
                    "stage": "provider_reply",
                    "coverage": "observed",
                    "windows": [packet | {"epoch": 1}],
                },
                {
                    "stage": "egress_rtp",
                    "coverage": "observed",
                    "windows": [packet | epoch],
                },
            ],
        },
    }
    result = capture.analyze(data)["reply"]
    assert result["end_to_end"]["status"] == expected


@pytest.mark.asyncio
async def test_playback_report_separates_clock_stall_from_listener_overflow(
    monkeypatch,
):
    import asyncio
    from types import SimpleNamespace

    from call_probe import sip_media

    monkeypatch.setattr(sip_media, "bind_pair", lambda _: (None, None))
    peer = SimpleNamespace(
        cfg=SimpleNamespace(bind=None),
        played=0,
        emit=lambda *_: None,
        output=asyncio.Queue(1),
    )
    media = sip_media.Media(peer)
    media.packets = {k * 160: b"\x80" * 160 for k in (0, 1, 3, 4)}
    media.first.set()
    media.next = 0
    now = iter([20.0, 20.06, 20.06, 20.114, 20.134, 20.154])
    monkeypatch.setattr(sip_media, "clock", lambda: next(now))

    async def tick(deadline):
        if media.next == 800:
            raise StopAsyncIteration
        return deadline + 0.02 if media.next != 320 else 20.134

    monkeypatch.setattr(sip_media, "tick", tick)
    with pytest.raises(StopAsyncIteration):
        await media.playout()
    stats = media.playback_report()
    assert stats["empty_ms"] == 20
    assert stats["missed_deadlines"] == 2
    assert stats["max_late_ms"] == 34
    assert stats["listener_discarded"] == 3
    assert stats["listener_high_water"] == 1


@pytest.mark.asyncio
async def test_jitter_uses_wrapping_rtp_time(monkeypatch):
    import asyncio
    from types import SimpleNamespace

    from aiortc.rtp import RtpPacket

    from call_probe import sip_media

    monkeypatch.setattr(sip_media, "bind_pair", lambda _: (None, None))
    peer = SimpleNamespace(cfg=SimpleNamespace(bind=None), received=0)
    media = sip_media.Media(peer)
    media.receiver = SimpleNamespace(unprotect=lambda wire: wire)
    arrivals = iter([10.0, 10.02, 10.04])
    monkeypatch.setattr(sip_media, "clock", lambda: next(arrivals))
    indexes = iter(range(3))

    async def read(*_):
        i = next(indexes, None)
        if i is None:
            raise StopAsyncIteration
        return RtpPacket(
            sequence_number=i, timestamp=(i * 160 - 160) % 2**32, payload=b"\x80" * 160
        ).serialize()

    monkeypatch.setattr(asyncio.get_running_loop(), "sock_recv", read)
    with pytest.raises(StopAsyncIteration):
        await media.receive()
    assert media.playback_report()["jitter_ms"] == 0


@pytest.mark.parametrize("silent", [True, False])
def test_partial_window_keeps_silence_reason_without_diagnosing_damage(silent):
    raw = np.random.default_rng(42).integers(-5000, 5000, 8000, dtype=np.int16)
    capture = Evidence()
    capture.enable(True)
    output = raw.copy()
    if silent:
        output[:] = 0
    else:
        output[1600:2080] = 0
    capture.add("playout", output.tobytes(), 8000)
    packet = {
        "epoch": 1,
        "codec": "s16le",
        "at_us": 0,
        "rate": 8000,
        "channels": 1,
        "data_b64": base64.b64encode(raw.tobytes()).decode(),
    }
    source = {"stage": "provider_reply", "coverage": "partial", "windows": [packet]}
    data = {"recording": True, "evidence": {"recording": True, "stages": [source]}}
    result = capture.analyze(data)["reply"]["end_to_end"]
    assert result["status"] == "inconclusive"
    assert result["issues"] == []
    if silent:
        assert result["reason"] == "observed_silent_output"


async def test_adaptive_playout_retires_stall_delay_without_a_burst(monkeypatch):
    import asyncio
    from types import SimpleNamespace

    from call_probe import sip_media

    monkeypatch.setattr(sip_media, "bind_pair", lambda _: (None, None))
    peer = SimpleNamespace(
        cfg=SimpleNamespace(bind=None, adaptive=True),
        played=0,
        emit=lambda *_: None,
        output=asyncio.Queue(),
    )
    media = sip_media.Media(peer)
    media.first.set()
    media.next = 0
    now = 0.0
    times = []

    async def tick(deadline):
        nonlocal now
        if len(times) == 30:
            raise StopAsyncIteration
        now = deadline + (0.06 if len(times) == 3 else 0)
        times.append(now)
        for i in range(round(now * 50) + 1):
            if i * 160 >= media.next:
                media.packets[i * 160] = bytes(160)
        return max(deadline + 0.02, now)

    monkeypatch.setattr(sip_media, "clock", lambda: now)
    monkeypatch.setattr(sip_media, "tick", tick)
    with pytest.raises(StopAsyncIteration):
        await media.playout()
    assert min(b - a for a, b in itertools.pairwise(times)) >= 0.01499
    assert times[-1] == pytest.approx(0.62, abs=0.001)
    assert peer.played == 30
