"""Private SRTP offer and answer profile."""

import base64
import re
import secrets
from dataclasses import dataclass

MODES = {"pcmu": (0,), "g722": (9,), "prefer": (9, 0)}
NAMES = {0: "PCMU", 9: "G722"}


@dataclass(frozen=True, repr=False)
class Agreement:
    port: int
    key: bytes
    speech: tuple[int, ...]
    event: int | None
    digits: tuple[int, ...]


def offer(ip, port, key, codec="pcmu", event=101, digits=None):
    pts = MODES[codec]
    formats = " ".join(map(str, pts))
    maps = "".join(f"a=rtpmap:{pt} {NAMES[pt]}/8000\r\n" for pt in pts)
    if event:
        tones = ",".join(map(str, digits)) if digits and len(digits) < 16 else "0-15"
        formats += f" {event}"
        maps += f"a=rtpmap:{event} telephone-event/8000\r\na=fmtp:{event} {tones}\r\n"
    return (
        f"v=0\r\no=- {secrets.randbits(48)} 1 IN IP4 {ip}\r\ns=-\r\nc=IN IP4 {ip}\r\nt=0 0\r\n"
        f"m=audio {port} RTP/SAVP {formats}\r\n{maps}"
        f"a=crypto:1 AES_CM_128_HMAC_SHA1_80 inline:{base64.b64encode(key).decode()}\r\n"
        "a=ptime:20\r\na=sendrecv\r\n"
    )


def events(lines, pts):
    found = []
    for pt in pts:
        if not 96 <= pt <= 127:
            continue
        maps = [s.lower() for s in lines if s.startswith(f"a=rtpmap:{pt} ")]
        if maps != [f"a=rtpmap:{pt} telephone-event/8000"]:
            continue
        sets = [s.split(" ", 1)[1] for s in lines if s.startswith(f"a=fmtp:{pt} ")]
        if len(sets) > 1:
            raise ValueError
        digits = set()
        for item in (sets or ["0-15"])[0].split(","):
            if not re.fullmatch(r"[0-9]{1,3}(-[0-9]{1,3})?", item):
                raise ValueError
            bounds = list(map(int, item.split("-")))
            if not bounds[0] <= bounds[-1] <= 255:
                raise ValueError
            digits.update(range(bounds[0], bounds[-1] + 1))
        found.append((pt, digits))
    if len(found) > 1:
        raise ValueError
    return found[0] if found else (None, set())


def digit_one_available(sdp, port):
    lines = sdp.splitlines()
    try:
        [media] = [s for s in lines if s.startswith(f"m=audio {port} RTP/SAVP ")]
        return 1 in events(lines, list(map(int, media.split()[3:])))[1]
    except ValueError:
        return False


def negotiate(cfg, sdp, *, incoming=False):
    lines = sdp.splitlines()
    try:
        [media] = [line for line in lines if line.startswith("m=")]
        match = re.fullmatch(
            r"m=audio ([0-9]{1,5}) RTP/SAVP ((?:[0-9]{1,3} )*[0-9]{1,3})", media
        )
        if not match:
            raise ValueError
        pts = tuple(map(int, match[2].split()))
        if len(set(pts)) != len(pts) or max(pts) > 127:
            raise ValueError
        local = MODES[cfg.codec]
        event, digits = events(lines, pts)
        if incoming:
            speech = tuple(pt for pt in local if pt in pts)[:1]
        else:
            speech = tuple(pt for pt in pts if pt in local)
            if set(pts) - set(speech) - {101} or (101 in pts and event != 101):
                raise ValueError
        if not speech:
            raise ValueError
        for pt, name in NAMES.items():
            maps = [s.upper() for s in lines if s.startswith(f"a=rtpmap:{pt} ")]
            if maps and maps != [f"A=RTPMAP:{pt} {name}/8000"]:
                raise ValueError
        port = int(match[1])
        addresses = [line for line in lines if line.startswith("c=")]
        if not addresses or any(line != f"c=IN IP4 {cfg.ip}" for line in addresses):
            raise ValueError
        if not cfg.remote_ports[0] <= port < cfg.remote_ports[1] or port % 2:
            raise ValueError
        [crypto] = [line for line in lines if line.startswith("a=crypto:")]
        prefix = "a=crypto:1 AES_CM_128_HMAC_SHA1_80 inline:"
        if not crypto.startswith(prefix):
            raise ValueError
        key = base64.b64decode(crypto[len(prefix) :], validate=True)
        if len(key) != 30:
            raise ValueError
        for line in lines:
            if line.startswith(
                (
                    "a=rtcp",
                    "a=inactive",
                    "a=sendonly",
                    "a=recvonly",
                    "a=ice-",
                    "a=candidate",
                    "k=",
                )
            ):
                raise ValueError
            if line.startswith("a=ptime:") and line != "a=ptime:20":
                raise ValueError
            if line.startswith("a=maxptime:") and int(line.split(":")[1]) < 20:
                raise ValueError
        return Agreement(
            port,
            key,
            speech,
            event if 1 in digits else None,
            tuple(sorted(digits.intersection(range(16)))),
        )
    except ValueError:
        raise ValueError("unapproved PBX media answer") from None


def parse_answer(cfg, sdp):
    result = negotiate(cfg, sdp)
    return result.port, result.key
