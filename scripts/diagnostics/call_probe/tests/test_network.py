import asyncio

import pytest

from call_probe.network import Impairment, Link


def test_separate_reproducible_packet_schedules():
    spec = Impairment(delay_ms=(15, 65), loss="one_percent", seed=4792)

    def plan(lane):
        link = Link(spec, lane)
        return [link.plan() for _ in range(3000)]

    a = plan("caller")
    assert a == plan("caller")
    assert a != plan("reply")
    assert 10 < a.count(None) < 60
    assert all(15 <= ms <= 65 for ms in a if ms is not None)


def test_one_way_burst_and_unmodified_control():
    spec = Impairment(direction="reply", loss="burst", seed=2)
    down = Link(spec, "reply")
    up = Link(spec, "caller")
    lost = [n for n in range(441) if down.plan() is None]
    assert len(lost) == 9
    for start in range(0, 9, 3):
        assert lost[start : start + 3] == list(range(lost[start], lost[start] + 3))
    assert all(up.plan() == 0 for _ in range(441))
    assert Link(Impairment(), "caller").plan() == 0


@pytest.mark.parametrize(
    "kw",
    [
        {"loss": "other"},
        {"direction": "both_legs"},
        {"seed": True},
        {"delay_ms": (-1, 2)},
        {"delay_ms": (100, 1)},
        {"delay_ms": (0, 5000)},
    ],
)
def test_bad_profiles_are_rejected_before_dialing(kw):
    with pytest.raises(ValueError):
        Impairment(**kw)


@pytest.mark.asyncio
async def test_cancellation_drains_pending_packets():
    link = Link(Impairment(delay_ms=(65, 65)), "reply")
    link.submit(b"private")
    assert link.report()["pending"] == 1
    link.close()
    assert link.report()["pending"] == 0
    assert link.report()["cancelled"] == 1
    assert "private" not in repr(link.report())


@pytest.mark.asyncio
async def test_scheduled_arrival_keeps_original_bytes_and_counts_reordering(
    monkeypatch,
):
    link = Link(Impairment(delay_ms=(15, 65)), "caller")
    delays = iter([40, 0, None])
    monkeypatch.setattr(link, "plan", lambda: next(delays))
    for payload in (b"first", b"second", b"third"):
        link.submit(payload)
    async with asyncio.timeout(1):
        assert await link.receive() == b"second"
        assert await link.receive() == b"first"
    stats = link.report()
    assert (stats["total"], stats["lost"], stats["reordered"]) == (3, 1, 1)
    link.close()


def test_network_options_only_apply_to_private_sip(tmp_path, monkeypatch):
    from call_probe.tools import configured

    monkeypatch.setenv("VXPIPE_QA_API_KEY", "test")
    profile = tmp_path / "web.toml"
    profile.write_text("""[network]
loss = "burst"
""")
    with pytest.raises(ValueError, match="private SIP"):
        configured(profile)


@pytest.mark.asyncio
async def test_ready_queue_has_a_hard_limit_and_closes_without_delivery():
    link = Link(Impairment(), "caller")
    for i in range(500):
        link.submit(bytes([i % 256]))
    assert link.report()["pending"] <= 32
    assert link.report()["overflow"] > 0
    link.close()
    assert link.report()["pending"] == 0


def test_profile_normalizes_delay_and_rejects_unknown_fields(tmp_path):
    from call_probe.tools import configured

    path = tmp_path / "test.toml"
    path.write_text("[sip]\n[network]\nseeds=42\n")
    with pytest.raises(ValueError, match="network"):
        configured(path)
    assert Impairment(delay_ms=[1, 2]) == Impairment(delay_ms=(1, 2))
