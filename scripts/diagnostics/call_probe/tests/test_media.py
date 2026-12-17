import asyncio
import json

import numpy as np
from aiortc import RTCConfiguration, RTCPeerConnection, RTCSessionDescription

from call_probe.media import Microphone, Peer


async def test_real_opus_round_trip_and_listener_during_silence():
    remote = RTCPeerConnection(RTCConfiguration(iceServers=[]))
    events = []
    heard = asyncio.Event()
    reply = Microphone(lambda *args: None)
    remote.addTrack(reply)
    voice = (np.sin(np.arange(9600) * 0.05) * 12000).astype("<i2").tobytes()

    async def playback(data):
        if np.max(np.frombuffer(data, dtype="<i2")) > 1000:
            heard.set()

    @remote.on("datachannel")
    def opened(ch):
        @ch.on("message")
        def ready(msg):
            assert json.loads(msg)["type"] == "client-ready"
            ch.send(json.dumps({"type": "bot-ready", "label": "rtvi-ai"}))
            reply.put("hello", voice)

    async def offer(data):
        await remote.setRemoteDescription(
            RTCSessionDescription(data["sdp"], data["type"])
        )
        await remote.setLocalDescription(await remote.createAnswer())
        return {"sdp": remote.localDescription.sdp, "type": "answer"}

    peer = Peer(playback, lambda *args: events.append(args))
    try:
        async with asyncio.timeout(10):
            await peer.connect(offer)
            await heard.wait()
            peer.mic.put("request", voice)
            incoming = remote.getReceivers()[0].track
            while True:
                frame = await incoming.recv()
                if np.max(frame.to_ndarray()) > 1000:
                    break
            assert frame.sample_rate == 48000
            stats = await peer.inbound_stats()
            assert len(stats) == 1
            assert stats[0]["received"] > 0
            assert stats[0]["lost"] == 0
            assert stats[0]["jitter_ms"] >= 0
            assert any(row[0] == "speech_started" for row in events)
    finally:
        await peer.close()
        await remote.close()


async def test_mic_tail_and_timestamps():
    events = []
    mic = Microphone(lambda *args: events.append(args))
    mic.put("say", b"\x11\x00" * 1000)
    first, tail = await mic.recv(), await mic.recv()
    assert tail.pts - first.pts == 960
    assert np.count_nonzero(tail.to_ndarray()) == 40
    assert [row[0] for row in events] == ["speech_started", "speech_finished"]


async def test_playout_gaps_and_failed_workers_are_observable():
    events = []
    peer = Peer(None, lambda *row: events.append(row))
    peer.frames.put_nowait(bytes(640))
    task = asyncio.create_task(peer.playout())
    try:
        for _ in range(2):
            await asyncio.wait_for(peer.output.get(), 1)
        assert ("listener_gap", 20) in events
        failure = asyncio.get_running_loop().create_future()
        failure.set_exception(RuntimeError("private"))
        peer.completed(failure)
        assert ("media_error", None) in events
    finally:
        task.cancel()
        await asyncio.gather(task, return_exceptions=True)
        await peer.close()


def test_mic_stop_uses_native_track_events():
    mic = Microphone(lambda kind, value: None)
    mic.stop()


async def test_unavailable_packet_stats_are_unknown():
    peer = Peer(None, lambda *args: None)
    try:
        assert await peer.inbound_stats() is None
    finally:
        await peer.close()
