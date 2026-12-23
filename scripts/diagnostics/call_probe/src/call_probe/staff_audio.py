"""One-second signatures for the private SIP fixture. Store only FFT bin IDs."""

import numpy as np

# Disjoint, non-repeating 50 Hz bins, five listener frames per note.
BINS = {
    "staff": (12, 38, 22, 52, 18, 46, 34, 56, 26, 42),
    "caller": (48, 16, 54, 24, 40, 14, 50, 36, 44, 58),
}


def signal(side):
    t = np.arange(4800) / 48000
    tones = np.sin(2 * np.pi * 50 * np.outer(BINS[side], t))
    return (tones * 6000).astype("<i2").tobytes()


class Detector:
    def __init__(self, side):
        self.expected = np.repeat(BINS[side], 5)
        self.frames = []

    def listen(self, pcm):
        samples = np.frombuffer(pcm, "<i2")
        if len(samples) != 320:
            raise ValueError("expected 20 ms of 16 kHz audio")
        power = np.abs(np.fft.rfft(samples)) ** 2
        peak = int(power.argmax())
        clear = power[peak] > max(160**2 * 100**2, power.sum() * 0.55)
        self.frames.append(peak if clear else 0)

    def report(self):
        # Align the whole signature, including a possible lost opening.
        size = len(self.expected)
        padded = np.pad(self.frames, size)
        windows = np.lib.stride_tricks.sliding_window_view(padded, size)
        matches = windows == self.expected
        counts = matches.sum(axis=1)
        best = matches[counts.argmax()]
        # Allow a single mixed frame at a note boundary, but never
        # bridge two consecutive gaps in the matching sequence.
        indices = np.flatnonzero(best)
        runs = np.split(indices, np.flatnonzero(np.diff(indices) > 2) + 1)
        longest = max(runs, key=len)
        received = len(longest) >= 30
        return {
            "received": received,
            "opening": received and bool(indices[0] <= 1),
            "missing_prefix_ms": int(indices[0]) * 20 if received else None,
            "matched_frames": int(best.sum()),
            "continuous_matches": len(longest),
        }
