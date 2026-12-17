"""Ephemeral caller-side windows and matching, scoped to one authorized run."""

import base64
import itertools
import time
import uuid
from collections import deque

import av
import numpy as np
from aiortc.codecs.g711 import PcmuDecoder
from aiortc.codecs.opus import OpusDecoder
from aiortc.jitterbuffer import JitterFrame

from .analysis import Audio, locate


def decode(packets):
    if not packets or len(packets) > 512:
        return None
    formats = {(p["codec"], p["rate"], p["channels"], p["epoch"]) for p in packets}
    if len(formats) != 1:
        return None
    for before, after in itertools.pairwise(packets):
        if (
            before.get("sequence") is not None
            and after.get("sequence") != (before["sequence"] + 1) % 65536
        ):
            return None
        if before.get("timestamp") is not None and after.get("timestamp") != (
            before["timestamp"] + before["samples"]
        ) % (1 << 32):
            return None
    codec, rate, channels, _ = formats.pop()
    if codec == "pcmu" and rate == 8000:
        decoder = PcmuDecoder()
    elif codec == "opus" and rate == 48000:
        decoder = OpusDecoder()
    elif codec == "s16le" and channels == 1:
        decoder = None
    else:
        return None
    raw = []
    size = 0
    mono = av.AudioResampler(format="s16", layout="mono", rate=rate)
    for packet in packets:
        data = base64.b64decode(packet["data_b64"], validate=True)
        if decoder:
            for frame in decoder.decode(JitterFrame(data, size // 2)):
                for f in mono.resample(frame):
                    pcm = f.to_ndarray().tobytes()
                    raw.append(pcm)
                    size += len(pcm)
        else:
            raw.append(data)
            size += len(data)
        if size > rate * 20:
            return None
    return Audio(np.frombuffer(b"".join(raw), dtype="<i2"), rate) if size else None


class Evidence:
    def __init__(self):
        self.local = {}
        self.enabled = False
        self._clips = {}

    def enable(self, allowed):
        self.enabled = allowed is True
        if not self.enabled:
            self.local.clear()
            self._clips.clear()

    def clip(self, stage, reference):
        ref, clip, until = self._clips[stage]
        if self.enabled and reference == ref and time.monotonic() < until:
            return clip
        raise KeyError("expired clip")

    def add(self, stage, pcm, rate):
        if not self.enabled:
            return
        q = self.local.setdefault(stage, deque(maxlen=500))
        q.append((time.monotonic(), pcm, rate))

    def snapshot(self):
        now = time.monotonic()
        return {
            k: [item for item in q if now - item[0] <= 10]
            for k, q in self.local.items()
        }

    def analyze(self, report, local=None, window=10):
        capture = report.get("evidence") or {}
        if (
            not report.get("recording")
            or not capture.get("recording")
            or not self.enabled
        ):
            self.enable(False)
            return {"status": "withheld"}
        stages = {}
        metadata = {}
        for key, frames in (self.snapshot() if local is None else local).items():
            if frames and len({rate for _, _, rate in frames}) == 1:
                rate = frames[0][2]
                samples = np.frombuffer(
                    b"".join(data for _, data, _ in frames), dtype="<i2"
                )
                stages[key] = Audio(samples[-window * rate :], rate)
        for entry in capture.get("stages", []):
            key = entry["stage"]
            packets = entry["windows"]
            if packets:
                cutoff = packets[-1]["at_us"] - window * 1000000
                packets = [p for p in packets if p["at_us"] > cutoff]
            metadata[key] = {
                "coverage": entry["coverage"],
                "frames": entry.get("frames", len(packets)),
                "filtered_tail": any(p.get("filtered_tail") for p in packets),
                "epochs": len({p["epoch"] for p in packets}),
            }
            if packets:
                metadata[key].update(
                    first_us=packets[0]["at_us"],
                    last_us=packets[-1]["at_us"],
                    codec=packets[0]["codec"],
                    rate=packets[0]["rate"],
                )
            try:
                stages[key] = decode(packets)
            except (ValueError, KeyError, av.error.FFmpegError):
                stages[key] = None
        result = {
            "status": capture.get("status", "partial"),
            "stages": metadata,
            "held_input_frames": capture.get("held_input_frames", 0),
            "observer_dropped": capture.get("observer_dropped"),
            "excluded": capture.get("excluded"),
        }
        accepted = (
            "native_accepted" if stages.get("native_accepted") else "stt_accepted"
        )
        paths = {
            "caller": ["sent", "caller_rtp", "normalized_input", accepted],
            "reply": [
                "provider_reply",
                "converted_reply",
                "egress_pcm",
                "egress_rtp",
                "playout",
            ],
        }
        for direction, names in paths.items():
            report = locate({name: stages.get(name) for name in names})
            if (
                capture.get("observer_dropped")
                or any(
                    metadata.get(name, {}).get("coverage") == "partial"
                    for name in names
                )
            ) and report["status"] != "inconclusive":
                report["status"] = "partial"
            if capture.get("observer_dropped"):
                report["first_change"] = None
            result[direction] = report
        if not self.enabled:
            return {"status": "withheld"}
        self._clips = {
            k: (uuid.uuid4().hex, v, time.monotonic() + 10)
            for k, v in stages.items()
            if v
        }
        result["clips"] = {
            k: {
                "id": ref,
                "duration_ms": 1000 * len(v.samples) / v.rate,
                "rate": v.rate,
            }
            for k, (ref, v, _) in self._clips.items()
        }
        return result
