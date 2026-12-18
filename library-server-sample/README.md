# Library frontdesk

Run from this directory with Python 3.11+ and uv.

```sh
uv run --with-requirements requirements.txt python server.py
```

Connect an MCP client to `http://127.0.0.1:8791/mcp` using Streamable HTTP and no auth.
Try `search_books({"query":"Charles Dickens"})` or `search_books({"query":"war Tolstoy"})`.
For a query like `Emma by Jane Austen`, the catalog matches the title and author
separately. Other searches match all supplied words anywhere in the record.

Edit [books.py](books.py) to change the fictional catalog and restart.

For live QA checks with the private Asterisk demo, see the [Vxpipe call probe skill](SKILL.md).

## Set up the flow

Choose [Asterisk](flow-asterisk.json) for a private SIP account or
[Telnyx](flow-telnyx.json) for a Telnyx number. These QA exports use
placeholders. Both enable audio recording. Review recording, models, voices
and credential names before publishing. The older [flow.json](flow.json)
is a simpler Telnyx example without a separate membership agent.

1. Keep this anonymous sample on loopback. Vxpipe's production clients require
   HTTPS URLs resolving to public addresses. On a shared host, restrict ingress
   to the Vxpipe service and route only `/mcp` and `/webhook` to the sample.
   Keep `/approve/` on a separate operator-only loopback listener. Do not
   publish the sample through a public proxy or tunnel. The standalone
   development listener accepts connections from other local processes.
2. Connect the HTTPS `/mcp` endpoint in tenant Services with authentication
   **None**. Check that `search_books` appears. Replace the sample MCP ID in
   the tool and its prompt mention for both reception and **Membership details**.
3. For Asterisk, replace the example SIP credential ID in both `service`
   and `sip_credential_id` for the caller and librarian. Set the librarian's
   extension (the example uses `1002`). For Telnyx, use your flow number
   for incoming calls and a different, answerable number for **Librarian**.
   The Telnyx transfer presents the incoming number. A human accepts the
   transfer by pressing **1**.
4. In the flow editor, open **Account verification → Tools** and edit
   `data_request`. Enter the HTTPS `/webhook` URL. In the QA exports,
   **Account verification** and **Membership details** can read
   `library_card`. Leave `verified` unset and use it as the success field.
   Review the shared data and save the tool. Follow the
   [receiver setup](../docs/en/usage/integrations.md#register-the-receiver)
   to configure the endpoint ID and tenant public key.
   Save and validate the flow before publishing.

After approval, **Membership details** reads the renewal date. Ask for the
shelf of *Emma* by Jane Austen. The same agent should use `search_books`
and answer C31. Its query should contain only catalog terms. To test a
transfer instead, request the front desk first and ask after the handoff.

## Approve a demo renewal

Book search works without credentials. For the webhook, supply these variables to the
process through your private environment before starting it.

| Variable | Value |
| --- | --- |
| LIBRARY_API | Vxpipe HTTPS origin, without an API path |
| LIBRARY_TENANT | Expected tenant key from Console |
| LIBRARY_ENDPOINT_ID | Endpoint ID for this exact webhook URL |
| LIBRARY_PUBLIC_KEYS | Tenant public key (`whpk_`), optionally followed by a space and the previous public key during rotation |

Use one tenant, one webhook URL and one process. The sample verifies
[Standard Webhooks v2a](../docs/en/usage/integrations.md#verify-a-delivery)
with the configured endpoint ID and public key. Only Vxpipe signs deliveries.
The signed body supplies a temporary `response_token` for this request.
No tenant API key is needed. The approval link carries only the request ID.
Keep credentials out of flow JSON, logs and URLs. Restart the sample
after changing settings, between calls.

After a signed `POST /webhook`, open the printed loopback link in a trusted browser
on the server machine. Opening the page approves immediately. Keep logs private.
Each visit sends the same authenticated
`POST /api/data-requests/{request_id}` with the signed request ID in the path
and this JSON body. Vxpipe handles notification automatically without a query flag.

```json
{"variables":{"library_card":{"verified":true,"status":"active","renew_by":"2027-06-30"}}}
```

The page checks the [receipt](../docs/en/usage/platform-api.md#respond-to-a-data-request).
HTTP 200 with `participant_unavailable` means the agent left and no variables
changed. A committed update can have a queued, pending (202) or withdrawn
notification. Queue acceptance does not confirm speech.
Reopening the link relies on Vxpipe's receipt handling.
The server keeps each token in memory until its request expires or the process restarts. Use synthetic
calls only. A click simulates verification. No real library account is checked.

## Tests

```sh
uv run --with-requirements requirements.txt python -B -m unittest
```

The tests use signed fixtures and a mock callback. With the umbrella's Lynx tools
installed, `bash test/laws.sh` checks the catalog and approval models.
