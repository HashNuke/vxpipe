"""Launch the operator-selected local provider worker with no call credentials."""

import asyncio
import base64
import json
import os

from .api import ProbeError


class Speech:
    def __init__(self, runner):
        self.runner = runner
        self.child = None
        self.closing = False

    async def start(self, voice, emit):
        self.emit = emit
        self.child = await asyncio.create_subprocess_exec(
            self.runner,
            "probe-speech",
            env={
                k: os.environ[k]
                for k in ("PATH", "HOME", "XDG_STATE_HOME")
                if k in os.environ
            },
            stdin=asyncio.subprocess.PIPE,
            stdout=asyncio.subprocess.PIPE,
            stderr=asyncio.subprocess.DEVNULL,
            limit=1400000,
        )
        self.ready = asyncio.get_running_loop().create_future()
        self.audio = None
        self.reader = asyncio.create_task(self.receive())
        await self.send("start", voice)
        await asyncio.wait_for(self.ready, 12)

    async def receive(self):
        try:
            while line := await self.child.stdout.readline():
                kind, value = json.loads(line)
                if kind == "ready":
                    self.ready.set_result(True)
                elif kind == "audio":
                    self.audio.set_result(base64.b64decode(value, validate=True))
                elif kind in ("listener_partial", "listener_final"):
                    self.emit(kind, value)
                else:
                    break
        except (
            ValueError,
            TypeError,
            AttributeError,
            OSError,
            asyncio.InvalidStateError,
        ):
            return
        finally:
            if not self.closing:
                for future in (self.ready, self.audio):
                    if future is not None and not future.done():
                        future.set_exception(ProbeError("speech worker stopped"))
                self.emit("provider_error", None)

    async def send(self, kind, value):
        self.child.stdin.write((json.dumps([kind, value]) + "\n").encode())
        await self.child.stdin.drain()

    async def listen(self, pcm):
        await self.send("listen", base64.b64encode(pcm).decode())

    async def synthesize(self, text):
        self.audio = asyncio.get_running_loop().create_future()
        await self.send("say", text)
        return await self.audio

    async def close(self):
        if not self.child:
            return
        self.closing = True
        self.child.stdin.close()
        try:
            await asyncio.wait_for(self.child.wait(), 1)
        except TimeoutError:
            self.child.kill()
            await self.child.wait()
        await self.reader
