"""One bounded delay line per impaired direction of a private SRTP call."""

import asyncio
import random
from dataclasses import asdict, dataclass

LOSS = {"none": 0, "half_percent": 0.005, "one_percent": 0.01, "burst": 0}


@dataclass(frozen=True)
class Impairment:
    seed: int = 0
    direction: str = "both"
    delay_ms: tuple[int, int] = (0, 0)
    loss: str = "none"
    order: str = "natural"

    def __post_init__(self):
        if (
            type(self.seed) is not int
            or not 0 <= self.seed < 2**32
            or self.direction not in ("caller", "reply", "both")
            or not isinstance(self.loss, str)
            or self.loss not in LOSS
            or self.order not in ("natural", "swap", "preserve")
            or not isinstance(self.delay_ms, (tuple, list))
            or len(self.delay_ms) != 2
            or any(type(ms) is not int for ms in self.delay_ms)
            or not 0 <= self.delay_ms[0] <= self.delay_ms[1] <= 200
        ):
            raise ValueError("invalid impairment profile")
        if self.order == "swap" and (self.loss != "none" or any(self.delay_ms)):
            raise ValueError("isolated swaps require zero delay and no loss")
        object.__setattr__(self, "delay_ms", tuple(self.delay_ms))


class Link:
    def __init__(self, spec, lane):
        self.spec = spec
        self.enabled = spec.direction in ("both", lane)
        self.loss = random.Random(f"{spec.seed}:{lane}:loss")
        self.delay = random.Random(f"{spec.seed}:{lane}:delay")
        self.offset = self.loss.randrange(145)
        self.swap = random.Random(f"{spec.seed}:{lane}:swap").randrange(49)
        self.last_due = 0.0
        self.slot = 0
        self.ready = asyncio.Queue(32)
        self.timers = {}
        self.total = self.lost = self.reordered = self.highest = 0
        self.overflow = self.cancelled = self.high_water = self.delivered = 0
        self.elapsed = self.maximum = 0.0
        self.closed = False

    def plan(self):
        if not self.enabled:
            return 0
        slot = self.slot
        if self.spec.order == "swap":
            self.slot = (slot + 1) % 50
            return 30 if slot == self.swap else 0
        self.slot = (slot + 1) % 147
        delay = self.delay.randint(*self.spec.delay_ms)
        if self.spec.loss == "burst":
            if self.offset <= slot < self.offset + 3:
                return None
        elif self.loss.random() < LOSS[self.spec.loss]:
            return None
        return delay

    @property
    def pending(self):
        return len(self.timers) + self.ready.qsize()

    def submit(self, data):
        if self.closed:
            return
        self.total += 1
        delay = self.plan()
        if delay is None:
            self.lost += 1
            return
        if self.pending >= 32:
            self.overflow += 1
            return
        loop = asyncio.get_running_loop()
        index = self.total
        start = loop.time()
        due = start + delay / 1000
        if self.enabled and self.spec.order == "preserve":
            # Equal asyncio deadlines have unspecified ordering.
            due = max(due, self.last_due + 0.000001)
            self.last_due = due
        self.timers[index] = loop.call_at(due, self.arrive, index, start, data)
        self.high_water = max(self.high_water, self.pending)

    def arrive(self, index, start, data):
        del self.timers[index]
        self.ready.put_nowait((index, start, data))

    async def receive(self):
        index, start, data = await self.ready.get()
        ms = (asyncio.get_running_loop().time() - start) * 1000
        self.delivered += 1
        self.elapsed += ms
        self.maximum = max(self.maximum, ms)
        self.reordered += int(index < self.highest)
        self.highest = max(self.highest, index)
        return data

    def close(self):
        self.closed = True
        self.cancelled += self.pending
        for timer in self.timers.values():
            timer.cancel()
        self.timers.clear()
        while not self.ready.empty():
            self.ready.get_nowait()

    def report(self):
        return {
            "profile": asdict(self.spec),
            "total": self.total,
            "lost": self.lost,
            "reordered": self.reordered,
            "delivered": self.delivered,
            "overflow": self.overflow,
            "cancelled": self.cancelled,
            "pending": self.pending,
            "high_water": self.high_water,
            "mean_delay_ms": round(self.elapsed / self.delivered, 2)
            if self.delivered
            else None,
            "max_delay_ms": round(self.maximum, 2) if self.delivered else None,
        }
