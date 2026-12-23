import numpy as np
import pytest

from call_probe.staff_audio import Detector, signal


def playback(side, skip_ms=0):
    data = np.frombuffer(signal(side), "<i2")[::6].astype(float) * 0.3
    # Round-trip through 8 kHz, 8 bit mu-law and play at the listener rate.
    codes = np.rint(127 * np.log1p(255 * np.abs(data) / 32768) / np.log(256))
    pcm = np.sign(data) * np.expm1(codes * np.log(256) / 127) * 32768 / 255
    return np.repeat(pcm, 2).astype("<i2")[skip_ms * 16 :]


def measure(expected, samples):
    detector = Detector(expected)
    padded = np.pad(samples, (113, 640))
    for offset in range(0, len(padded) - 319, 320):
        detector.listen(padded[offset : offset + 320].tobytes())
    return detector.report()


@pytest.mark.parametrize("side", ["staff", "caller"])
def test_match_the_correct_direction_and_opening(side):
    result = measure(side, playback(side))
    assert result["received"] and result["opening"]
    assert result["missing_prefix_ms"] <= 20
    clipped = measure(side, playback(side, 220))
    assert clipped["received"] and not clipped["opening"]
    assert 200 <= clipped["missing_prefix_ms"] <= 240


def test_echo_ringback_noise_reversed_and_isolated_fragments_are_not_a_pass():
    staff = playback("staff")
    for audio in [
        playback("caller"),
        staff[::-1],
        staff[:4800],
        (np.sin(np.arange(32000) * np.pi * 440 / 8000) * 6000).astype("<i2"),
        np.random.default_rng(42).integers(-3000, 3000, 32000, dtype="<i2"),
    ]:
        result = measure("staff", audio)
        assert not result["received"] and result["missing_prefix_ms"] is None


def test_private_pickup_never_sends_acceptance_and_pins_both_endpoints(tmp_path):
    from dataclasses import replace

    from call_probe.answer import fixture
    from call_probe.staff import Staff, validate

    caller = replace(fixture(tmp_path, caller=True), extension="2125")
    validate(caller, tmp_path)
    for wrong in [
        replace(caller, extension="2001"),
        replace(caller, username="1002"),
        replace(caller, ip="172.20.0.3"),
    ]:
        with pytest.raises(ValueError):
            validate(wrong, tmp_path)
    for backup in [False, True]:
        witness = Staff(tmp_path, backup=backup)
        assert witness.cfg.username == ("1003" if backup else "1002")
        assert witness.origin == "2125" and not witness.confirm_requested
        assert witness.greeting() == signal("staff")


def test_scattered_matches_are_not_continuous():
    frames = np.frombuffer(signal("staff"), "<i2")[::3].copy().reshape(-1, 320)
    frames.reshape(10, 5, 320)[:, 3:, :] = 0
    d = Detector("staff")
    for frame in frames:
        d.listen(frame.tobytes())
    assert not d.report()["received"]


async def test_failed_receiver_ends_session_promptly(monkeypatch, tmp_path):
    import asyncio
    from dataclasses import replace
    from types import SimpleNamespace
    from unittest.mock import AsyncMock

    from call_probe.answer import fixture
    from call_probe.staff import Staff, measure

    started = asyncio.Event()

    async def fail(self):
        self.registered.set()
        await started.wait()
        raise ValueError("bad offer")

    async def start(_):
        started.set()

    monkeypatch.setattr(Staff, "run", fail)
    peer = SimpleNamespace(
        cfg=replace(fixture(tmp_path, caller=True), extension="2125"),
        network=None,
        listener=None,
    )
    session = SimpleNamespace(peer=peer, close=AsyncMock(), start=start)
    with pytest.raises(ExceptionGroup) as error:
        await asyncio.wait_for(measure(session, tmp_path), 1)
    assert isinstance(error.value.exceptions[0], ValueError)
    session.close.assert_awaited_once()
    assert peer.listener is None


@pytest.mark.parametrize("failure", [None, "start", "receiver", "cancel"])
async def test_wait_for_cleanup_after_receiver_stops(monkeypatch, tmp_path, failure):
    import asyncio
    from dataclasses import replace
    from types import SimpleNamespace
    from unittest.mock import AsyncMock, Mock

    from call_probe.answer import fixture
    from call_probe.staff import Staff, measure

    owner = asyncio.current_task()
    closed = asyncio.Event()
    deregistered = asyncio.Event()
    hung_up = asyncio.Event()
    real_sleep = asyncio.sleep

    async def close():
        if failure == "cancel":
            owner.cancel()
        closed.set()
        await real_sleep(0.01)
        hung_up.set()

    async def immediate(_):
        await real_sleep(0)

    async def receiver(self):
        self.registered.set()
        self.connected.set()
        await closed.wait()
        await real_sleep(0)
        if failure in ("receiver", "cancel"):
            raise ValueError("receiver failed during close")
        self.stopped.set()
        await real_sleep(0.02)
        self.removed = True
        deregistered.set()

    monkeypatch.setattr(Staff, "run", receiver)
    monkeypatch.setattr(asyncio, "sleep", immediate)
    peer = SimpleNamespace(
        cfg=replace(fixture(tmp_path, caller=True), extension="2125"),
        network=None,
        listener=None,
        mic=Mock(),
    )
    session = SimpleNamespace(
        peer=peer,
        close=close,
        start=AsyncMock(return_value={"call_id": "test", "revision": 1}),
        state="ended",
    )
    if failure == "cancel":
        owner = asyncio.create_task(measure(session, tmp_path))
        with pytest.raises(ExceptionGroup) as caught:
            await owner
        assert isinstance(caught.value.exceptions[0], ValueError)
        assert hung_up.is_set()
        return
    if failure:
        if failure == "start":
            session.start.side_effect = TimeoutError()
        with pytest.raises(ExceptionGroup):
            await measure(session, tmp_path)
    else:
        assert (await measure(session, tmp_path))["removed"]
    assert hung_up.is_set()
    if failure not in ("receiver", "cancel"):
        assert deregistered.is_set()


def test_interior_loss_is_not_a_missing_opening():
    frames = np.frombuffer(signal("staff"), "<i2")[::3].copy().reshape(-1, 320)
    frames[10:12] = 0
    detector = Detector("staff")
    for frame in frames:
        detector.listen(frame.tobytes())
    report = detector.report()
    assert report["received"] and report["opening"]
    assert report["missing_prefix_ms"] == 0
    assert report["continuous_matches"] == 38
