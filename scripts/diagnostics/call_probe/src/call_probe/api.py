"""Pinned HTTP origin. Media signaling never carries the tenant credential."""

import re
from urllib.parse import urlsplit

import httpx


class ProbeError(Exception):
    """Only fixed, non-sensitive messages are safe for tool responses."""


def segment(value):
    if not isinstance(value, str) or not re.fullmatch(r"[a-zA-Z0-9_-]{1,128}", value):
        raise ValueError("invalid route")
    return value


class API:
    def __init__(
        self, origin, tenant, participant, revision, key, *, transport=None, sip=False
    ):
        url = urlsplit(origin)
        local = url.hostname in ("127.0.0.1", "::1")
        if (
            not url.hostname
            or url.username is not None
            or url.path
            or url.query
            or url.fragment
            or not (url.scheme == "https" or local and url.scheme == "http")
        ):
            raise ValueError("expected HTTPS origin or loopback")
        self.base = "/api/tenants/" + segment(tenant)
        self.participant = segment(participant)
        self.revision = revision
        self.key = key
        self.sip = sip
        self.client = httpx.AsyncClient(
            base_url=origin,
            transport=transport,
            trust_env=False,
            timeout=6,
            follow_redirects=False,
        )
        self.call_id = None

    async def request(self, path, body=None, *, token=None, grant=False, method="POST"):
        headers = {"authorization": "Bearer " + token} if token else {}
        if grant:
            headers["x-vxpipe-probe-grant"] = self.grant
        response = await self.client.request(method, path, headers=headers, json=body)
        if not response.is_success:
            raise ProbeError(f"request declined ({response.status_code})")
        return response.json()

    async def prepare(self, name, rid):
        args = {"profile": name, "revision": self.revision, "request_id": rid}
        if self.sip:
            args["transport"] = "sip"
        payload = await self.request(
            self.base + "/participants/" + self.participant + "/calls",
            {"diagnostics": args},
            token=self.key,
        )
        self.call_id = segment(payload["call"]["call_id"])
        self.path = self.base + "/calls/" + self.call_id
        info = payload["diagnostics"]
        if (
            info["profile"] != name
            or info["revision"] != self.revision
            or info["transcription"] is not True
        ):
            raise ProbeError("profile mismatch")
        self.grant = info["grant"]
        if self.sip:
            self.nonce = info["sip_nonce"]
            self.extension = segment(info["sip_extension"])
        else:
            self.join = payload["join_token"]["token"]
        return info

    async def offer(self, offer):
        if self.sip:
            nonce, self.nonce = self.nonce, None
            return {"sip_nonce": nonce, "sip_extension": self.extension}
        token, self.join = self.join, None
        if not token:
            raise ProbeError("already joined")
        session = await self.request(
            self.path + "/participants/" + self.participant + "/sessions",
            {},
            token=token,
        )
        data = session["session"]["transport"]["request_data"]
        return await self.request(
            "/api/rtvi/offer",
            {**offer, "requestData": {"session_id": data["session_id"]}},
        )

    async def renew(self):
        return (
            await self.request(
                self.path + "/diagnostics/renew", {}, token=self.key, grant=True
            )
        )["lease_ms"]

    async def evidence(self):
        evidence = await self.request(
            self.path + "/diagnostics", token=self.key, grant=True, method="GET"
        )
        if evidence["call_id"] != self.call_id or evidence["revision"] != self.revision:
            raise ProbeError("evidence mismatch")
        return evidence

    async def hangup(self):
        result = await self.request(self.path + "/hangup", {}, token=self.key)
        return result.get("status", result.get("call", {}).get("state"))
