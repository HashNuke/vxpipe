"""Compare authorized mono PCM windows from the same direction. No transcript input."""

import itertools
from dataclasses import dataclass

import av
import numpy as np


@dataclass(frozen=True)
class Audio:
    samples: np.ndarray
    rate: int

    def __post_init__(self):
        if self.samples.ndim != 1 or self.samples.dtype != np.int16:
            raise ValueError("expected signed 16-bit mono audio")
        if not 8000 <= self.rate <= 96000 or len(self.samples) > self.rate * 10:
            raise ValueError("expected an audio window of at most ten seconds")

    def resample(self, rate):
        if self.rate == rate:
            return self.samples
        if not self.samples.size:
            return self.samples
        converter = av.AudioResampler(format="s16", layout="mono", rate=rate)
        frame = av.AudioFrame.from_ndarray(
            np.ascontiguousarray(self.samples)[None, :], format="s16", layout="mono"
        )
        frame.sample_rate = self.rate
        frames = converter.resample(frame) + converter.resample(None)
        if not frames:
            return np.empty(0, dtype=np.int16)
        return np.concatenate([part.to_ndarray().ravel() for part in frames])


def _overlap_lag(x, y, corr):
    # Server and caller monotonic clocks have no shared origin. Search all
    # offsets with at least 200 ms of overlap, or the whole shorter clip.
    minimum = min(3200, len(x), len(y))
    offsets = np.arange(minimum - len(x), len(y) - minimum + 1)
    left = np.maximum(0, -offsets)
    right = np.maximum(0, offsets)
    length = np.minimum(len(x) - left, len(y) - right)

    def energy(signal, start):
        sums = np.r_[0.0, np.cumsum(signal * signal)]
        return sums[start + length] - sums[start]

    # Weight similarity by shared energy so a tiny matching edge cannot
    # outrank a strong speech match that spans most of the window.
    a, b = energy(x, left), energy(y, right)
    scores = np.divide(
        corr[offsets],
        np.sqrt(np.sqrt(a * b)),
        out=np.zeros(len(offsets)),
        where=np.minimum(a, b) > length * 32**2,
    )
    peak = np.argmax(scores)
    # Two nearly equal matches a packet or more apart give no unique interval.
    if scores[peak] <= 0 or np.any(
        (np.abs(offsets - offsets[peak]) >= 320) & (scores >= scores[peak] * 0.95)
    ):
        return None
    return int(offsets[peak])


def _aligned(x, y, *, local=False):
    # FFT of the linear cross-correlation. Preserve gaps rather than time-warping.
    n = 1 << (len(x) + len(y) - 1).bit_length()
    corr = np.fft.irfft(np.fft.rfft(y, n) * np.fft.rfft(x, n).conj(), n)
    if local:
        limit = min(len(x), len(y)) // 2
        offsets = np.arange(-limit, limit + 1)
        lag = int(offsets[np.argmax(corr[offsets])])
    else:
        lag = _overlap_lag(x, y, corr)
        if lag is None:
            return None
    x, y = x[max(-lag, 0) :], y[max(lag, 0) :]
    length = min(len(x), len(y))
    return lag, x[:length], y[:length]


def _similarity(x, y):
    norm = np.sqrt(np.sum(x * x) * np.sum(y * y))
    return float(np.sum(x * y) / norm) if norm else 0.0


def _frames(x, y):
    issues = []
    previous = None
    # Ignore weak room noise suppressed by an ordinary speech codec.
    floor = max(32, 0.12 * np.percentile(np.abs(x), 98))
    for start in range(0, len(x) - 319, 320):
        a, b = x[start : start + 320], y[start : start + 320]
        kind = None
        if np.std(a) > floor:
            if np.mean(b * b) < 32**2:
                kind = "dropout"
            elif (
                previous is not None
                and np.array_equal(b, previous)
                and not np.array_equal(a, x[start - 320 : start])
            ):
                kind = "repeat"
            elif np.mean(np.abs(b) >= 32767) > 0.05 and np.max(np.abs(a)) < 32767:
                kind = "clipping"
            elif (
                _similarity(a - a.mean(), b - b.mean()) < 0.45
                and _similarity(np.abs(np.fft.rfft(a))[1:], np.abs(np.fft.rfft(b))[1:])
                < 0.7
            ):
                kind = "distortion"
            elif not 0.02 <= np.mean(b * b) / np.mean(a * a) <= 50:
                kind = "level"
        elif np.std(a) < 32 and np.std(b) > max(128, floor * 2):
            kind = "unexpected_audio"
        previous = b
        ms = start // 16
        if kind:
            if issues and issues[-1]["kind"] == kind and issues[-1]["end_ms"] == ms:
                issues[-1]["end_ms"] += 20
            else:
                issues.append({"kind": kind, "start_ms": ms, "end_ms": ms + 20})
    return issues


def _drift(x, y):
    # A single discontinuity does not establish a stable clock difference.
    points = []
    for i in np.linspace(0, min(len(x), len(y)) - 480, 11, dtype=int):
        shift, left, right = _aligned(x[i : i + 480], y[i : i + 480], local=True)
        if _similarity(left, right) > 0.52:
            points.append((i, shift))
    if len(points) < 6:
        return None
    t, offsets = np.array(points).T
    slope, intercept = np.polyfit(t, offsets, 1)
    if (
        abs(slope) * np.ptp(t) > 6
        and np.max(np.abs(offsets - (slope * t + intercept))) <= 1.5
    ):
        return {
            "kind": "drift",
            "ppm": round(slope * 1e6),
            "start_ms": int(t[0]) / 16,
            "end_ms": int(t[-1] + 480) / 16,
        }
    return None


def _packet_edit(a, b, rate):
    """Only diagnose exact interior PCM edits with unchanged voiced context."""
    step, rem = divmod(rate, 50)
    lost = len(a) - len(b)
    if rem or lost < 0 or lost % step or len(b) < 5 * step:
        return None
    diff = np.flatnonzero(a[: len(b)] != b)
    if not diff.size:
        return None
    start = int(diff[0]) // step * step
    stop = start + (lost or step * 2)
    if start < step * 2 or len(a) - stop < step * 2:
        return None
    if not np.array_equal(a[stop:], b[stop - lost :]):
        return None
    if any(
        np.std(window) < 32
        for window in (
            a[start - 2 * step : start],
            a[start:stop],
            a[stop : stop + 2 * step],
        )
    ):
        return None
    if lost:
        # A repeated boundary can admit more than one equally valid cut.
        if np.array_equal(
            a[start - step : start], a[stop - step : stop]
        ) or np.array_equal(a[start : start + step], a[stop : stop + step]):
            return None
        kind = "missing_chunk"
    elif np.array_equal(a[start:stop], np.roll(b[start:stop], step)):
        kind = "reordered"
    else:
        return None
    return {
        "kind": kind,
        "start_ms": start * 1000 // rate,
        "end_ms": stop * 1000 // rate,
    }


def compare(source: Audio, output: Audio, *, narrowband=False):
    a, b = source.samples, output.samples
    unknown = {"status": "inconclusive", "issues": []}
    if not len(a) or not len(b):
        return unknown
    if np.array_equal(a, b) and source.rate != output.rate:
        return {"status": "changed", "issues": [{"kind": "rate"}]}
    if (
        source.rate == output.rate
        and not np.array_equal(a, b)
        and np.array_equal(a, b.byteswap())
    ):
        return {"status": "changed", "issues": [{"kind": "byte_order"}]}
    if (
        source.rate == output.rate
        and not narrowband
        and (issue := _packet_edit(a, b, source.rate))
    ):
        return {"status": "changed", "issues": [issue]}
    # Compare only the shared passband. Keep the unfiltered clips for listening.
    if narrowband or min(source.rate, output.rate) == 8000:
        if source.rate > 8000:
            source = Audio(source.resample(8000)[-80000:], 8000)
        if output.rate > 8000:
            output = Audio(output.resample(8000)[-80000:], 8000)
    x, y = (audio.resample(16000).astype(float) for audio in (source, output))
    if min(len(x), len(y)) < 320 or np.mean(x * x) < 32**2:
        return unknown
    if not np.any(b):
        # Silence is observable, but gives no alignment or proof of a mute.
        return {**unknown, "reason": "observed_silent_output"}
    if min(len(x), len(y)) >= 8000 and (issue := _drift(x, y)):
        return {"status": "changed", "issues": [issue]}
    match = _aligned(x, y)
    if match is None:
        return {**unknown, "reason": "ambiguous_alignment"}
    lag, left, right = match
    confidence = _similarity(left, right)
    if confidence < 0.45:
        return unknown
    issues = _frames(left, right)
    if lag < 0:
        # A peak after an internal splice does not prove a missing prefix.
        if (
            len(left) >= 1600
            and np.mean(left[:1600] ** 2) > 32**2
            and _similarity(left[:1600], right[:1600]) < 0.45
        ):
            return unknown
        for issue in issues:
            issue["start_ms"] -= lag / 16
            issue["end_ms"] -= lag / 16
        if -lag >= 320 and np.mean(x[:-lag] ** 2) > 32**2:
            issues.insert(0, {"kind": "truncation", "start_ms": 0, "end_ms": -lag / 16})
    if len(x) - len(y) + lag >= 320 and np.mean(x[len(y) - lag :] ** 2) > 32**2:
        issues.append(
            {
                "kind": "truncation",
                "start_ms": (len(y) - lag) / 16,
                "end_ms": len(x) / 16,
            }
        )
    return {
        "status": "changed" if issues else "clean",
        "lag_ms": lag / 16,
        "overlap": {
            "source_start_ms": max(0, -lag) / 16,
            "output_start_ms": max(0, lag) / 16,
            "duration_ms": len(left) / 16,
        },
        "similarity": round(confidence, 4),
        "issues": issues,
    }


def _upper_band(source, output, result):
    """Measure 4–7 kHz relative to 300–3400 Hz on the same aligned interval."""
    unknown = {"status": "inconclusive"}
    overlap = result.get("overlap")
    if not overlap or min(source.rate, output.rate) < 16000:
        return unknown
    length = round(overlap["duration_ms"] * 16)
    if length < 3200:
        return unknown
    window = np.hanning(length)
    freq = np.fft.rfftfreq(length, 1 / 16000)
    shared = (freq >= 300) & (freq < 3400)
    upper = (freq >= 4000) & (freq < 7000)

    def spectrum(audio, offset):
        start = round(offset * 16)
        samples = audio.resample(16000)[start : start + length]
        if len(samples) != length:
            return None
        return np.fft.rfft(samples * window)

    x = spectrum(source, overlap["source_start_ms"])
    y = spectrum(output, overlap["output_start_ms"])
    if x is None or y is None:
        return unknown

    def power(spec, band):
        return 2 * np.sum(abs(spec[band]) ** 2) / (length * np.sum(window**2))

    sx, sy = power(x, shared), power(y, shared)
    hx, hy = power(x, upper), power(y, upper)
    if min(sx, sy, hx) < 32**2 or hx < sx * 0.01:
        return unknown
    delta = 10 * np.log10(max(hy / sy, 1e-12) / (hx / sx))
    # Extra noise in the upper band cannot establish signal retention.
    status = "inconclusive"
    if delta < -6:
        status = "attenuated"
    elif abs(delta) <= 3:
        cross = np.where(upper, x.conj() * y, 0)
        corr = np.fft.irfft(cross, length) / np.sum(window**2)
        if max(corr[np.arange(-16, 17)]) >= 0.5 * np.sqrt(hx * hy):
            status = "retained"
    return {"status": status, "relative_db": round(float(delta), 2)}


def locate(stages: dict[str, Audio | None], *, sip=False):
    observed = [(k, v) for k, v in stages.items() if v is not None]
    missing = [k for k, v in stages.items() if v is None]
    comparisons = []
    first = None
    for (a, x), (b, y) in itertools.pairwise(observed):
        endpoint = sip and (a == "sent" or b == "playout")
        result = compare(x, y, narrowband=endpoint)
        if endpoint:
            result["upper_band"] = _upper_band(x, y, result)
        comparisons.append({"from": a, "to": b, **result})
        if first is None and result["status"] == "changed":
            first = [a, b]
    if not comparisons or any(c["status"] == "inconclusive" for c in comparisons):
        status = "inconclusive"
    elif missing:
        status = "partial"
    else:
        status = "changed" if first else "clean"
    return {
        "status": status,
        "first_change": first,
        "missing": missing,
        "comparisons": comparisons,
    }
