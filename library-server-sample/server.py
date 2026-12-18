"""Run one local library demo with the official Python MCP SDK."""

import asyncio
import os
import re
import time
from dataclasses import dataclass, field
from datetime import datetime
from pathlib import Path
from uuid import UUID

import httpx
import uvicorn
from mcp.server.fastmcp import FastMCP
from standardwebhooks.webhooks import WebhookAsymmetric, WebhookVerificationError
from starlette.responses import FileResponse, PlainTextResponse, Response

from books import BOOKS

ORIGIN = "http://127.0.0.1:8791"
CARD = {"verified": True, "status": "active", "renew_by": "2027-06-30"}


@dataclass(frozen=True)
class Approval:
    expires_at: float
    token: str = field(repr=False)


pending: dict[str, Approval] = {}
mcp = FastMCP("Library", stateless_http=True, json_response=True, log_level="WARNING")


@mcp.tool()
def search_books(query: str) -> str:
    """Search by title, author or genre. Returns title, author, genre, availability and shelf."""
    terms = query.casefold().split()
    title, _, author = " ".join(terms).rpartition(" by ")

    def matches_book(book):
        record = book.casefold()
        if title and author:
            name, writer, *_ = record.split(" | ")
            return all(word in name for word in title.split()) and all(
                word in writer for word in author.split()
            )
        return terms and all(word in record for word in terms)

    matches = [book for book in BOOKS if matches_book(book)]
    return "\n".join(matches) or "No matches."


@mcp.custom_route("/webhook", methods=["POST"])
async def webhook(request):
    endpoint = os.getenv("LIBRARY_ENDPOINT_ID")
    keys = os.getenv("LIBRARY_PUBLIC_KEYS", "").split()
    if not endpoint or not keys:
        return Response(status_code=503)
    headers = ("webhook-id", "webhook-timestamp", "webhook-signature")
    if any(len(request.headers.getlist(name)) != 1 for name in headers):
        return Response(status_code=401)
    try:
        verifier = WebhookAsymmetric(endpoint, keys)
    except RuntimeError:
        return Response(status_code=503)
    try:
        data = verifier.verify(await request.body(), dict(request.headers))
        rid = data["request_id"]
        if rid != request.headers["webhook-id"] or UUID(rid).version != 4:
            return Response(status_code=400)
        if data["tenant"] != os.environ["LIBRARY_TENANT"]:
            return Response(status_code=403)
        token = data["response_token"]
        if not isinstance(token, str) or not re.fullmatch(r"vxdr_[A-Za-z0-9_-]{43}", token):
            return Response(status_code=400)
        expiry = datetime.fromisoformat(data["expires_at"]).timestamp()
    except WebhookVerificationError:
        return Response(status_code=401)
    except (ValueError, KeyError, TypeError, OverflowError, OSError):
        return Response(status_code=400)

    if expiry <= time.time():
        return Response(status_code=410)
    # Keep no caller speech or account data. Vxpipe owns callback idempotency.
    approval = Approval(expiry, token)
    if rid in pending:
        return Response(status_code=202 if pending[rid] == approval else 409)
    pending[rid] = approval
    asyncio.get_running_loop().call_later(expiry - time.time(), pending.pop, rid, None)
    print(f"Approve demo renewal {ORIGIN}/approve/{rid}", flush=True)
    return Response(status_code=202)


@mcp.custom_route("/approve/{rid}", methods=["GET", "POST"])
async def approve(request):
    if (
        request.headers.get("host") != "127.0.0.1:8791"
        or "x-forwarded-for" in request.headers
    ):
        return Response(status_code=404)
    if request.method == "GET":
        return FileResponse(
            Path(__file__).with_name("approval.html"),
            headers={
                "Cache-Control": "no-store",
                "X-Frame-Options": "DENY",
                "Referrer-Policy": "no-referrer",
            },
        )
    if (
        request.headers.get("origin") != ORIGIN
        or request.headers.get("x-library-approve") != "1"
    ):
        return Response(status_code=403)

    rid = request.path_params["rid"]
    approval = pending.get(rid)
    if approval is None:
        return PlainTextResponse("Unknown request.", 404)
    if approval.expires_at <= time.time():
        return PlainTextResponse("Request expired.", 410)

    api = os.environ["LIBRARY_API"].rstrip("/")
    try:
        async with httpx.AsyncClient(trust_env=False) as client:
            response = await client.post(
                f"{api}/api/data-requests/{rid}",
                headers={"Authorization": f"Bearer {approval.token}"},
                json={"variables": {"library_card": CARD}},
            )
    except httpx.HTTPError:
        return PlainTextResponse("Update unconfirmed. Reload to retry.", 502)
    if response.status_code not in (200, 202):
        return PlainTextResponse(f"Update failed (HTTP {response.status_code}).", 502)
    # A requester who left the call gets a final failure receipt even on HTTP 200.
    try:
        receipt = response.json()
    except ValueError:
        receipt = None
    if isinstance(receipt, dict) and receipt.get("request_id") == rid:
        if receipt.get("failure_reason") == "participant_unavailable":
            return PlainTextResponse(
                "The verification agent left. No variables changed."
            )
        if receipt.get("committed_at"):
            if receipt.get("superseded_at"):
                return PlainTextResponse(
                    "Variables updated. Agent notification withdrawn."
                )
            if receipt.get("queued_at"):
                return PlainTextResponse("Call variables updated!")
            return PlainTextResponse(
                "Call variables updated! Agent notification pending.", 202
            )
    return PlainTextResponse("Update unconfirmed. Reload to retry.", 502)


app = mcp.streamable_http_app()

if __name__ == "__main__":
    if (os.getenv("LIBRARY_ENDPOINT_ID") or os.getenv("LIBRARY_PUBLIC_KEYS")) and (
        not os.getenv("LIBRARY_API", "").startswith("https://")
        or not os.getenv("LIBRARY_TENANT")
        or not os.getenv("LIBRARY_ENDPOINT_ID")
        or not os.getenv("LIBRARY_PUBLIC_KEYS")
    ):
        raise SystemExit(
            "Set the HTTPS API origin, tenant, endpoint ID and public key."
        )
    uvicorn.run(app, host="127.0.0.1", port=8791, proxy_headers=False, access_log=False)
