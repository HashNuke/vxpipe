"""Matched receiver trials using the Open Speech Repository human speech fixtures.

Use a virtual 20 ms clock and feed already decrypted payloads. Private echo covers
the socket and SRTP path. Silence between words does not count as lost speech.
"""

import asyncio
import wave
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import patch

import av
import numpy as np
import pytest
from aiortc.rtp import RtpPacket

from call_probe import sip_media
from call_probe.network import Impairment, Link


def packets(n):
    codec = av.CodecContext.create("pcm_mulaw", "w")
    codec.sample_rate = 8000
    codec.layout = "mono"
    codec.format = "s16"
    path = (
        Path(__file__).resolve().parents[4]
        / "apps/vxpipe_call_engine/test/fixtures/speech/acoustic_acceptance"
        / f"OSR_us_000_{n}_8k.wav"
    )
    with wave.open(str(path)) as clip:
        assert (clip.getframerate(), clip.getnchannels(), clip.getsampwidth()) == (
            8000,
            1,
            2,
        )
        assert clip.getnframes() >= 80000
        raw = np.frombuffer(clip.readframes(80000), dtype="<i2").reshape(-1, 160)
    out = []
    for i, chunk in enumerate(raw):
        pcm = av.AudioFrame.from_ndarray(chunk[None, :], format="s16", layout="mono")
        pcm.sample_rate = 8000
        packet = RtpPacket(
            sequence_number=i, timestamp=i * 160, payload=bytes(codec.encode(pcm)[0])
        )
        out.append(packet.serialize())
    return out, raw


async def trial(
    source, raw, loss, span, seed, enabled, adaptive=False, *, stalls=False
):
    link = Link(Impairment(delay_ms=span, loss=loss, seed=seed), "reply")
    wire = []
    for i, data in enumerate(source):
        delay = link.plan()
        if delay is not None:
            wire.append((20 * i + delay, data))
    wire.sort()
    first_stamp = RtpPacket.parse(wire[0][1]).timestamp
    thin = not any(
        RtpPacket.parse(packet).timestamp >= first_stamp
        for t, packet in wire[1:]
        if t <= wire[0][0] + 40
    )
    queue = asyncio.Queue()
    ready = asyncio.Event()
    now = 0

    async def read(*_):
        ready.set()
        return await queue.get()

    async def advance(until):
        nonlocal now
        while wire and wire[0][0] <= until:
            now, data = wire.pop(0)
            await ready.wait()
            ready.clear()
            queue.put_nowait(data)
            await ready.wait()
        now = until

    async def tick(deadline):
        if media.next >= len(source) * 160:
            raise StopAsyncIteration
        stall = 63 if stalls and len(played_at) % 50 == 25 else 0
        await advance(round(deadline * 1000) + stall)
        return max(deadline + 0.02, now / 1000)

    played_at = []
    peer = SimpleNamespace(
        cfg=SimpleNamespace(bind=None, conceal=enabled, adaptive=adaptive),
        tap=lambda stage, *_: (
            played_at.append(now) if stage == "sip_buffered" else None
        ),
        received=0,
        drops=0,
        played=0,
        emit=lambda *_: None,
        output=asyncio.Queue(),
    )
    with (
        patch.object(sip_media, "bind_pair", lambda _: (None, None)),
        patch.object(sip_media, "clock", lambda: now / 1000),
        patch.object(sip_media, "tick", tick),
        patch.object(asyncio.get_running_loop(), "sock_recv", read),
    ):
        media = sip_media.Media(peer)
        media.receiver = SimpleNamespace(unprotect=lambda wire: wire)
        task = asyncio.create_task(media.receive())
        try:
            arrival = wire[0][0]
            await advance(wire[0][0])
            offset = media.next // 160
            try:
                await media.playout()
            except StopAsyncIteration:
                pass
        finally:
            task.cancel()
            await asyncio.gather(task, return_exceptions=True)
    pcm = np.stack(
        [
            np.frombuffer(peer.output.get_nowait(), "<i2")
            for _ in range(peer.output.qsize())
        ]
    )
    if stalls:
        assert media.missed == 10
        if not adaptive:
            return media.discarded
        assert np.min(np.diff(played_at)) >= 15
        assert played_at[-1] == (len(source) - 1) * 20 + 40
    assert media.resyncs == media.discarded == 0, (
        "timestamp reset invalidates reference alignment"
    )
    ref = raw[offset : offset + len(pcm)]
    assert len(ref) == len(pcm)
    empty = (np.std(pcm[:, 40:-40], axis=1) < 32) & (np.std(ref, axis=1) > 300)
    assert np.max(np.abs(pcm.astype(float))) < 32767
    assert not np.any((np.std(pcm, axis=1) > 300) & (np.std(ref, axis=1) < 32))
    startup = played_at[0] - arrival
    assert media.playback_report()["adaptive"] is adaptive
    assert media.playback_report()["startup_extra_ms"] == startup - 40
    assert startup == (60 if adaptive and thin else 40)
    if adaptive:
        return empty.sum() * 20, media.concealed * 20, peer.drops, startup
    return empty.sum() * 20, media.concealed * 20, peer.drops


@pytest.mark.parametrize(
    "loss,span",
    [
        ("none", (0, 0)),
        ("none", (15, 35)),
        ("none", (15, 65)),
        ("half_percent", (0, 0)),
        ("one_percent", (0, 0)),
        ("burst", (0, 0)),
        ("one_percent", (15, 65)),
    ],
)
async def test_matched_playout(loss, span):
    runs = []
    for number in ("0010", "0030"):
        source, raw = packets(number)
        for seed in (4792, 7281, 391):
            async with asyncio.timeout(5):
                control = await trial(source, raw, loss, span, seed, False)
                candidate = await trial(source, raw, loss, span, seed, True)
            assert control[2] == candidate[2]
            assert candidate[0] <= control[0]
            runs.append((control, candidate))
    baseline, recovery = np.sum(runs, axis=0)
    print(loss, span, "gap ms / concealed ms / discarded packets", baseline, recovery)
    if loss == "none" and span[1] <= 35:
        assert not np.any(recovery)
    elif loss == "burst":
        assert recovery[0] == baseline[0] > 0
        assert recovery[1] == 0
    else:
        assert recovery[0] < baseline[0]


@pytest.mark.parametrize("span", [(0, 0), (15, 35), (15, 65)])
async def test_adaptive_startup_only_waits_for_a_thin_buffer(span):
    source, raw = packets("0010")
    starts = set()
    discarded = 0
    for seed in (4792, 7281, 391):
        async with asyncio.timeout(10):
            baseline = await trial(source, raw, "none", span, seed, False)
            recovered = await trial(
                source, raw, "none", span, seed, False, adaptive=True
            )
        assert recovered[2] == 0
        assert recovered[0] == 0
        starts.add(recovered[3])
        discarded += baseline[2]
    if span == (15, 65):
        assert starts == {40, 60} and discarded > 0


async def test_repeated_scheduler_stalls_do_not_accumulate_playout_latency():
    source, raw = packets("0010")
    args = (source, raw, "none", (0, 0), 4792, False)
    assert await trial(*args, stalls=True) >= 12
    assert await trial(*args, adaptive=True, stalls=True) == (0, 0, 0, 40)


@pytest.mark.parametrize("loss", ["one_percent", "burst"])
async def test_loss_during_catch_up_does_not_accumulate_stall_delay(loss):
    source, raw = packets("0010")
    result = await trial(
        source, raw, loss, (0, 0), 4792, False, adaptive=True, stalls=True
    )
    assert result[2] == 0
