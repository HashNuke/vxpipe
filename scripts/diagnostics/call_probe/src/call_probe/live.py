"""Opt-in deployment check. No transcripts, keys or media are printed."""

import asyncio
import sys
import uuid
from pathlib import Path

from .tools import configured


async def listen(run, cursor):
    async with asyncio.timeout(35):
        while True:
            batch = await run.events(cursor, 2000)
            for event in batch["events"]:
                if event["kind"] == "end":
                    raise RuntimeError("ended early")
                if event["kind"] == "listener_final" and event["value"].strip():
                    return batch["next_cursor"]
            cursor = batch["next_cursor"]


async def smoke(run):
    try:
        await run.start(uuid.uuid4().hex)
        cursor = await listen(run, 0)
        await run.say("greet", "Hello, what can you help me with?")
        await listen(run, cursor)
        if (await run.end("stop"))["state"] != "ended":
            raise RuntimeError("hangup unconfirmed")
    finally:
        await run.close()


async def main():
    await smoke(configured(Path(sys.argv[1])))


if __name__ == "__main__":
    try:
        asyncio.run(main())
    except Exception:  # noqa: BLE001 - avoid printing provider or transport errors
        raise SystemExit("Diagnostic smoke check failed") from None
