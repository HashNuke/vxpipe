import base64
import hashlib
import json
import os
import time
import unittest
from datetime import UTC, datetime
from unittest.mock import patch

import httpx
from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PrivateKey
from starlette.testclient import TestClient

import server


class LibraryTest(unittest.TestCase):
    def test_anonymous_mcp(self):
        with TestClient(server.app, base_url="http://127.0.0.1:8791") as client:

            def rpc(method, **params):
                result = client.post(
                    "/mcp",
                    headers={
                        "accept": "application/json, text/event-stream",
                        "mcp-protocol-version": "2025-11-25",
                    },
                    json={
                        "jsonrpc": "2.0",
                        "id": 1,
                        "method": method,
                        "params": params,
                    },
                )
                return result.json()["result"]

            self.assertEqual(
                [t["name"] for t in rpc("tools/list")["tools"]], ["search_books"]
            )

            def search(query):
                return rpc(
                    "tools/call", name="search_books", arguments={"query": query}
                )["content"][0]["text"]

            self.assertEqual(search("Emma by Jane Austen"), search("Emma"))
            self.assertIn("C31", search("Emma BY Jane Austen"))
            self.assertIn("No matches", search("Emma by Charles Dickens"))
            self.assertIn("No matches", search("Jane Austen by Emma"))
            self.assertNotIn("Emma", search("by"))
            self.assertIn("Bleak House", search("Dickens"))
            self.assertIn("Resurrection", search("Tolstoy"))
            self.assertIn("Middlemarch", search("Eliot"))
            self.assertIn("Great Expectations", search("Charles Dickens"))
            self.assertIn("Anna Karenina", search("Leo Tolstoy"))
            self.assertIn("War and Peace", search("war Tolstoy"))
            self.assertNotIn("Anna Karenina", search("war Tolstoy"))
            self.assertIn("A Wizard of Earthsea", search("le guin"))
            self.assertIn("available", search("DUNE"))
            self.assertNotIn("Dune", search("fantasy"))
            self.assertIn("No matches", search("unknown"))


class ApprovalTest(unittest.TestCase):
    rid = "84c6848e-dab5-4807-92e2-d38fb3b41cdb"
    path = "/approve/" + rid
    endpoint = "234f0ee6-f751-46ba-aa0d-9e2eaac5c321"
    key = Ed25519PrivateKey.generate()

    def setUp(self):
        self.sent = []
        self.status = 200
        self.receipt = {
            "request_id": self.rid,
            "committed_at": "2026-12-17T00:00:00Z",
            "queued_at": "2026-12-17T00:00:01Z",
            "superseded_at": None,
        }

        def respond(request):
            self.sent.append(request)
            return httpx.Response(self.status, json=self.receipt)

        server.pending.clear()
        self.enterContext(
            patch.dict(
                os.environ,
                LIBRARY_API="https://example.test",
                LIBRARY_TENANT="demo",
                LIBRARY_ENDPOINT_ID=self.endpoint,
                LIBRARY_PUBLIC_KEYS="whpk_"
                + base64.b64encode(self.key.public_key().public_bytes_raw()).decode(),
            )
        )
        make_client = httpx.AsyncClient
        self.enterContext(
            patch(
                "server.httpx.AsyncClient",
                side_effect=lambda **kw: make_client(
                    transport=httpx.MockTransport(respond)
                ),
            )
        )
        self.web = TestClient(
            server.app, base_url=server.ORIGIN, headers={"x-forwarded-for": "192.0.2.1"}
        )
        self.local = TestClient(
            server.app,
            base_url=server.ORIGIN,
            headers={"origin": server.ORIGIN, "x-library-approve": "1"},
        )
        self.expires = time.time() + 120

    def deliver(self, *, age=0, key=None, endpoint=None, duplicate=None, **changes):
        data = {
            "request_id": self.rid,
            "response_token": "vxdr_" + "a" * 43,
            "tenant": "demo",
            "call_id": "call_7",
            "expires_at": datetime.fromtimestamp(self.expires, UTC).isoformat(),
        }
        body = json.dumps(data | changes).encode()
        stamp = str(int(time.time()) - age)
        signed = f"{endpoint or self.endpoint}.{self.rid}.{stamp}.".encode() + body
        digest = hashlib.sha256(signed).digest()
        signature = base64.b64encode((key or self.key).sign(digest)).decode()
        headers = {
            "webhook-id": self.rid,
            "webhook-timestamp": stamp,
            "webhook-signature": "v2a," + signature,
        }
        pairs = list(headers.items())
        if duplicate:
            pairs.append((duplicate, headers[duplicate]))
        return self.web.post("/webhook", content=body, headers=pairs).status_code

    def test_rejects_duplicate_signature_headers(self):
        for name in ("webhook-id", "webhook-timestamp", "webhook-signature"):
            self.assertEqual(self.deliver(duplicate=name), 401)
        self.assertFalse(server.pending)

    def test_signed_approval(self):
        self.assertEqual(self.deliver(), 202)
        self.assertEqual(self.deliver(), 202)
        self.assertEqual(self.deliver(response_token="vxdr_" + "b" * 43), 409)
        self.assertEqual(self.deliver(expires_at="2099-12-01T00:00:00Z"), 409)
        self.assertEqual(self.web.post(self.path).status_code, 404)
        self.assertEqual(
            self.local.post(
                self.path, headers={"origin": "https://example.org"}
            ).status_code,
            403,
        )
        self.assertEqual(self.local.get(self.path).status_code, 200)
        self.assertFalse(self.sent)
        self.assertEqual(self.local.post(self.path).text, "Call variables updated!")
        self.assertEqual(self.local.post(self.path).status_code, 200)
        self.assertNotIn("vxdr_", repr(server.pending))
        request, replay = self.sent
        self.assertEqual(request.content, replay.content)
        self.assertEqual(request.method, "POST")
        self.assertEqual(
            str(request.url),
            f"https://example.test/api/data-requests/{self.rid}",
        )
        self.assertEqual(request.headers["authorization"], "Bearer vxdr_" + "a" * 43)
        self.assertEqual(
            json.loads(request.content),
            {
                "variables": {
                    "library_card": {
                        "verified": True,
                        "status": "active",
                        "renew_by": "2027-06-30",
                    }
                },
            },
        )

    def test_expired_approval_never_sends_the_token(self):
        self.assertEqual(self.deliver(), 202)
        with patch("server.time") as clock:
            clock.time.return_value = server.pending[self.rid].expires_at
            self.assertEqual(self.local.post(self.path).status_code, 410)
        self.assertFalse(self.sent)

    def test_approval_uses_only_the_matching_request_token(self):
        self.assertEqual(self.deliver(), 202)
        original = self.rid
        self.rid = "22222222-2222-4222-8222-222222222222"
        other = "vxdr_" + "b" * 43
        self.assertEqual(self.deliver(response_token=other), 202)
        self.receipt["request_id"] = self.rid
        self.assertEqual(self.local.post("/approve/" + self.rid).status_code, 200)
        self.receipt["request_id"] = original
        self.assertEqual(self.local.post(self.path).status_code, 200)
        self.assertEqual(self.sent[0].headers["authorization"], "Bearer " + other)
        self.assertEqual(self.sent[1].headers["authorization"], "Bearer vxdr_" + "a" * 43)
        self.assertNotIn("vxdr_", self.local.get(self.path).text)

    def test_requires_trusted_configuration(self):
        for name in (
            "LIBRARY_PUBLIC_KEYS",
            "LIBRARY_ENDPOINT_ID",
        ):
            with patch.dict(os.environ, {name: ""}):
                self.assertEqual(self.deliver(), 503)
        with patch.dict(os.environ, LIBRARY_PUBLIC_KEYS="malformed"):
            self.assertEqual(self.deliver(), 503)
        self.assertFalse(server.pending)

    def test_rejected(self):
        self.assertEqual(self.web.post("/webhook").status_code, 401)
        self.assertEqual(self.deliver(response_token=None), 400)
        self.assertEqual(self.deliver(response_token="bad"), 400)
        self.assertEqual(self.deliver(endpoint=self.rid), 401)
        self.assertEqual(self.deliver(key=Ed25519PrivateKey.generate()), 401)
        self.assertEqual(self.deliver(age=600), 401)
        self.assertEqual(self.deliver(tenant="other"), 403)
        self.assertEqual(self.deliver(request_id="other"), 400)
        self.assertEqual(self.deliver(expires_at="2000-01-01T00:00:00Z"), 410)
        self.assertEqual(self.local.post(self.path).status_code, 404)
        self.assertFalse(self.sent)

    def test_retry_and_pending(self):
        self.assertEqual(self.deliver(), 202)
        self.status = 503
        self.assertEqual(self.local.post(self.path).status_code, 502)
        self.status = 202
        self.receipt["queued_at"] = None
        self.assertIn("pending", self.local.post(self.path).text)
        self.assertEqual(self.local.post(self.path).status_code, 202)
        first, retry, replay = self.sent
        self.assertEqual(retry.content, replay.content)
        self.assertEqual(first.content, retry.content)

    def test_receipt_is_required_for_success(self):
        self.assertEqual(self.deliver(), 202)
        self.receipt = {
            "request_id": self.rid,
            "failed_at": "2026-12-17T00:00:01Z",
            "failure_reason": "participant_unavailable",
        }
        self.assertIn("No variables changed", self.local.post(self.path).text)
        self.receipt = {
            "request_id": self.rid,
            "committed_at": "2026-12-17T00:00:01Z",
            "queued_at": None,
            "superseded_at": "2026-12-17T00:00:03Z",
        }
        self.assertIn("withdrawn", self.local.post(self.path).text)
        self.receipt["request_id"] = "other"
        self.assertEqual(self.local.post(self.path).status_code, 502)
        self.receipt = {}
        self.assertEqual(self.local.post(self.path).status_code, 502)
