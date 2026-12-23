"""Measure both directions of one authorized private automatic pickup."""

import argparse
import asyncio
import json
import uuid
from dataclasses import replace
from pathlib import Path

from .answer import Answer, fixture
from .staff_audio import Detector, signal
from .tools import configured


def validate(cfg, root):
    expected = replace(fixture(root, caller=True), extension="2125")
    if (
        replace(cfg, ca_file=Path(cfg.ca_file), password_file=Path(cfg.password_file))
        != expected
    ):
        raise ValueError("private staff fixture required")


class Staff(Answer):
    def __init__(self, root, *, backup=False):
        self.backup = backup
        self.connected = asyncio.Event()
        self.caller = Detector("caller")
        super().__init__(root)
        self.origin = "2125"

    def receiver(self, root, codec):
        primary = super().receiver(root, codec)
        if self.backup:
            return replace(
                primary, username="1003", password_file=root / "1003.password"
            )
        return primary

    def greeting(self):
        return signal("staff")

    async def accept(self):
        await super().accept()
        self.connected.set()

    async def playback(self, pcm):
        self.caller.listen(pcm)


async def measure(session, root, *, backup=False):
    """For backup, the operator supplies a separate ringing primary."""
    validate(session.peer.cfg, root)
    if session.peer.network is not None:
        raise ValueError("clean network required")
    staff = Staff(root, backup=backup)
    greeting = Detector("staff")
    original = session.peer.listener

    async def monitor(pcm):
        greeting.listen(pcm)
        await original(pcm)

    session.peer.listener = monitor
    try:
        async with asyncio.TaskGroup() as group:
            task = group.create_task(staff.run())
            try:
                async with asyncio.timeout(50):
                    await staff.registered.wait()
                    info = await session.start(uuid.uuid4().hex)
                    await staff.connected.wait()
                    # Keep the reply distinct from the immediate pickup signature.
                    await asyncio.sleep(1.5)
                    session.peer.mic.put("reply", signal("caller"))
                    await asyncio.sleep(2)
            finally:
                cleanup = asyncio.create_task(finish(session, staff, task))
                cancelled = False
                while not cleanup.done():
                    try:
                        await asyncio.shield(cleanup)
                    except asyncio.CancelledError:
                        cancelled = True
                cleanup.result()
                if cancelled:
                    raise asyncio.CancelledError
    finally:
        session.peer.listener = original
    return {
        "call_id": info["call_id"],
        "revision": info["revision"],
        "staff_to_caller": greeting.report(),
        "caller_to_staff": staff.caller.report(),
        "removed": staff.removed,
        "ended": staff.ended and session.state == "ended",
    }


async def finish(session, staff, task):
    """Close the caller and join the receiver before leaving its task group."""
    try:
        await session.close()
    finally:
        if not task.done():
            try:
                await asyncio.wait_for(staff.stopped.wait(), 4)
            except TimeoutError:
                if not staff.stopped.is_set():
                    task.cancel()
        # Answer.run bounds deregistration separately. The group propagates errors.
        await asyncio.gather(task, return_exceptions=True)


async def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("profile", type=Path)
    parser.add_argument(
        "--backup", action="store_true", help="register 1003 instead of 1002"
    )
    args = parser.parse_args()
    root = Path.home() / ".local/state/vxpipe/qa-pbx"
    try:
        session = configured(args.profile)
        try:
            report = await measure(session, root, backup=args.backup)
        finally:
            await session.api.client.aclose()
    except Exception:  # noqa: BLE001 - suppress private transport details
        raise SystemExit(
            "Private pickup unconfirmed. Verify registrations and channels."
        ) from None
    print(json.dumps(report))
    if not (
        report["removed"]
        and report["ended"]
        and report["staff_to_caller"]["opening"]
        and report["caller_to_staff"]["opening"]
    ):
        raise SystemExit("Incomplete pickup evidence")


if __name__ == "__main__":
    asyncio.run(main())
