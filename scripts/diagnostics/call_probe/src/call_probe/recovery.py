"""One-packet voiced gap interpolation for the private PCMU listener."""

import numpy as np


def _extend(frame):
    # Correlate a fixed 7.5 ms tail against earlier pitch candidates (80–400 Hz).
    if frame is None:
        return None
    samples = frame.astype(float)
    tail = samples[-60:] - samples[-60:].mean()
    energy = np.linalg.norm(tail)
    if energy < 128 * np.sqrt(60):
        return None
    windows = np.lib.stride_tricks.sliding_window_view(samples[:-20], 60)
    candidates = windows - windows.mean(axis=1, keepdims=True)
    norms = np.linalg.norm(candidates, axis=1)
    strength = (candidates @ tail) / (energy * np.maximum(1, norms))
    strength[norms < 128 * np.sqrt(60)] = 0
    best = int(np.argmax(strength))
    if strength[best] < 0.5:
        return None
    period = 100 - best
    cycle = samples[-period:]
    if np.std(cycle) < 128:
        return None
    return np.resize(cycle, 160)


def bridge(before, after):
    """Crossfade forward and backward pitch estimates, or decline the gap."""
    if before is None or after is None:
        return None
    left = _extend(before)
    right = _extend(after[::-1])
    if left is None or right is None:
        return None
    weight = np.linspace(0, 1, 160)
    return np.rint(left * (1 - weight) + right[::-1] * weight).astype(np.int16)
