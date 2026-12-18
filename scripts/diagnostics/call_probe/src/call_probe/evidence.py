"""Ephemeral caller-side windows and matching, scoped to one authorized run."""

import asyncio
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


def _advances(before, after, step, modulus):
    if before is None:
        return after is None
    expected = before + step
    return after == expected or before < modulus and after == expected % modulus


def decode(packets):
    if not packets or len(packets) > 512:
        return None
    formats = {
        (
            p["codec"],
            p["rate"],
            p["channels"],
            p["epoch"],
            p.get("clock_rate", p["rate"]),
            p.get("segment"),
        )
        for p in packets
    }
    if len(formats) != 1:
        return None
    codec, rate, channels, _, clock, _ = formats.pop()
    if rate <= 0 or clock <= 0:
        return None
    for before, after in itertools.pairwise(packets):
        if not _advances(before.get("sequence"), after.get("sequence"), 1, 65536):
            return None
        # Converted samples can retain the original sender's timestamp clock.
        ticks, remainder = divmod(before.get("samples", 0) * clock, rate)
        if remainder or not _advances(
            before.get("timestamp"), after.get("timestamp"), ticks, 1 << 32
        ):
            return None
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


def _recent_segment(packets, window):
    if not packets:
        return []
    # A withheld frame or observer drop starts a new stage-local segment.
    # Even chunks without RTP coordinates must never bridge that boundary.
    segment = packets[-1].get("segment")
    cutoff = packets[-1]["at_us"] - window * 1000000
    start = len(packets) - 1
    while start:
        packet = packets[start - 1]
        if packet.get("segment") != segment or packet["at_us"] <= cutoff:
            break
        start -= 1
    return packets[start:]


def _compare_path(stages, names, epochs, complete, sip):
    observed = {name: stages.get(name) for name in names}
    observed_epochs = set().union(*(epochs.get(name, set()) for name in names))
    if None in observed_epochs or len(observed_epochs) > 1:
        return {
            "status": "inconclusive",
            "reason": "mixed_epochs",
            "first_change": None,
            "missing": [name for name, audio in observed.items() if not audio],
            "comparisons": [],
        }

    report = locate(observed, sip=sip)
    # Independent rolling windows may end at different times. Their common
    # samples can still reveal damage, but a shorter edge alone proves nothing.
    first = None
    for pair in report["comparisons"]:
        edge = [pair["from"], pair["to"]]
        if not complete.issuperset(edge):
            issues = [i for i in pair["issues"] if i["kind"] != "truncation"]
            if len(issues) != len(pair["issues"]):
                pair.update(issues=issues, uncertainty="rolling_window")
                if not issues:
                    pair["status"] = report["status"] = "inconclusive"
        if pair["status"] == "changed" and first is None:
            first = edge
    report["first_change"] = first
    return report


def _endpoints(names, stages, metadata, epochs, complete, report, capture, sip):
    source, target = names[0], names[-1]
    unknown = {"status": "inconclusive", "from": source, "to": target}
    if (
        capture.get("observer_dropped")
        or report.get("reason") == "mixed_epochs"
        or (
            source == "sent"
            and capture.get("held_input_frames", 0)
            > metadata.get(target, {}).get("excluded", 0)
        )
    ):
        return unknown
    for name in (source, target):
        entry = metadata.get(name)
        if not stages.get(name) or (
            entry
            and (
                entry["coverage"] not in ("observed", "partial")
                or (entry["excluded"] and not entry["current_segment"])
                or entry["observer_dropped"]
                or entry["filtered_tail"]
            )
        ):
            return unknown
    # When intermediates are absent, reuse the existing endpoint comparison.
    if len(report["comparisons"]) == 1:
        pair = report["comparisons"][0]
    else:
        direct = _compare_path(stages, [source, target], epochs, complete, sip)
        pair = direct["comparisons"][0]
    if any(
        metadata.get(k, {}).get("coverage") == "partial"
        or metadata.get(k, {}).get("excluded")
        for k in (source, target)
    ):
        return {
            **pair,
            "status": "inconclusive",
            "reason": pair.get("reason", "partial_coverage"),
            "issues": [],
        }
    return pair


class Evidence:
    def __init__(self, *, sip=False):
        self.sip = sip
        self.local = {}
        self.enabled = False
        self._clips = {}
        self.timer = None
        self.generation = 0

    def _schedule(self):
        if self.timer is not None:
            return
        deadlines = [q[0][0] + 10 for q in self.local.values() if q]
        deadlines.extend(until for _, _, until in self._clips.values())
        if deadlines:
            try:
                loop = asyncio.get_running_loop()
            except RuntimeError:
                return  # Offline comparisons have no session clock.
            self.timer = loop.call_later(
                max(0, min(deadlines) - time.monotonic()), self._expire
            )

    def _expire(self):
        self.timer = None
        now = time.monotonic()
        for stage, q in list(self.local.items()):
            while q and q[0][0] + 10 <= now:
                q.popleft()
            if not q:
                del self.local[stage]
        self._clips = {k: v for k, v in self._clips.items() if v[2] > now}
        self._schedule()

    async def compare_window(self, report, window):
        # The worker may finish after cancellation or permission withdrawal.
        # Publish only on the owning event loop and within the original grant.
        if not self.authorize(report):
            return {"status": "withheld"}
        generation = self.generation
        worker = Evidence(sip=self.sip)
        worker.enable(self.enabled)
        result = await asyncio.to_thread(
            worker.analyze, report, self.snapshot(), window
        )
        if generation != self.generation or not self.enabled:
            return {"status": "withheld"}
        self._clips = worker._clips
        self._schedule()
        return result

    def enable(self, allowed):
        self.enabled = allowed is True
        if not self.enabled:
            self.generation += 1
            if self.timer:
                self.timer.cancel()
                self.timer = None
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
        self._schedule()

    def snapshot(self):
        now = time.monotonic()
        return {
            k: [item for item in q if now - item[0] < 10] for k, q in self.local.items()
        }

    def authorize(self, report):
        capture = report.get("evidence") if isinstance(report, dict) else None
        if (
            self.enabled
            and isinstance(capture, dict)
            and report.get("recording") is True
            and capture.get("recording") is True
        ):
            return True
        self.enable(False)
        return False

    def analyze(self, report, local=None, window=10):
        if not self.authorize(report):
            return {"status": "withheld"}
        capture = report["evidence"]
        stages = {}
        metadata = {}
        epochs = {}
        complete = set()
        for key, frames in (self.snapshot() if local is None else local).items():
            if frames and len({rate for _, _, rate in frames}) == 1:
                rate = frames[0][2]
                samples = np.frombuffer(
                    b"".join(data for _, data, _ in frames), dtype="<i2"
                )
                stages[key] = Audio(samples[-window * rate :], rate)
        for entry in capture.get("stages", []):
            key = entry["stage"]
            packets = _recent_segment(entry["windows"], window)
            epochs[key] = {p.get("epoch") for p in packets}
            metadata[key] = {
                "coverage": entry["coverage"],
                "frames": entry.get("frames", len(entry["windows"])),
                "excluded": entry.get("excluded", 0),
                "observer_dropped": entry.get("observer_dropped", 0),
                "filtered_tail": any(p.get("filtered_tail") for p in packets),
                "epochs": len(epochs[key]),
                # The server increments the stage segment on every exclusion or
                # observer drop. A cumulative hold may predate this entire window.
                "current_segment": bool(packets)
                and packets[-1].get("segment")
                == entry.get("excluded", 0) + entry.get("observer_dropped", 0),
            }
            if packets:
                metadata[key].update(
                    first_us=packets[0]["at_us"],
                    last_us=packets[-1]["at_us"],
                    codec=packets[0]["codec"],
                    rate=packets[0]["rate"],
                    clock_rate=packets[0].get("clock_rate", packets[0]["rate"]),
                )
            try:
                audio = decode(packets)
            except (ValueError, KeyError, av.error.FFmpegError):
                audio = None
            if audio and len(audio.samples) > window * audio.rate:
                audio = Audio(audio.samples[-window * audio.rate :], audio.rate)
            elif (
                audio
                and capture.get("status") == "finished"
                and entry["coverage"] == "observed"
                and metadata[key]["frames"] == len(packets)
            ):
                complete.add(key)
            stages[key] = audio
        result = {
            "status": capture.get("status", "partial"),
            "stages": metadata,
            "held_input_frames": capture.get("held_input_frames", 0),
            "observer_dropped": capture.get("observer_dropped"),
            "excluded": capture.get("excluded"),
        }
        # Caller transcription can run alongside native voice. Its acceptance
        # cannot establish that the voice agent received a held or lost frame.
        native = metadata.get("native_accepted", {})
        native_path = result["held_input_frames"] or any(
            native.get(key) for key in ("frames", "excluded", "observer_dropped")
        )
        accepted = "native_accepted" if native_path else "stt_accepted"
        paths = {
            "caller": ["sent", "caller_rtp", "normalized_input", accepted],
            "reply": [
                "provider_reply",
                "converted_reply",
                "egress_pcm",
                "egress_rtp",
                *(
                    ["sip_buffered"]
                    if "sip_buffered" in stages or "sip_received" in stages
                    else []
                ),
                "playout",
            ],
        }
        for direction, names in paths.items():
            report = _compare_path(stages, names, epochs, complete, self.sip)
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
            report["end_to_end"] = _endpoints(
                names, stages, metadata, epochs, complete, report, capture, self.sip
            )
            result[direction] = report
        if not self.enabled:
            return {"status": "withheld"}
        self._clips = {
            k: (uuid.uuid4().hex, v, time.monotonic() + 10)
            for k, v in stages.items()
            if v
        }
        self._schedule()
        result["clips"] = {
            k: {
                "id": ref,
                "duration_ms": 1000 * len(v.samples) / v.rate,
                "rate": v.rate,
            }
            for k, (ref, v, _) in self._clips.items()
        }
        return result
