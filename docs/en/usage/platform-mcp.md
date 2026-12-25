---
title: Platform MCP
description: Connect an external AI client to Vxpipe's MCP endpoint to manage tenants, flows, calls and accounts.
sidebar:
  order: 8
---

Vxpipe exposes its own MCP server at `/mcp`. An external AI client, such as
Codex or Claude, can connect to it to list tenants, author and publish flows,
start calls and manage accounts. It uses the same operations as the
[Platform API](platform-api.md), authorized by browser login and consent rather
than an API key.

## Connect a client

In **Getting started**, choose **Connect MCP** or select **Platform MCP** in the progress list. Choose your client and copy the setup instructions for this installation. If you already connected, skip registration. You can return to **Services** at any time. **Go to dashboard** finishes setup without requiring a grant. If MCP is disabled or unavailable, finish directly from Services.


Configure an OAuth-capable MCP client with `https://YOUR_HOST/mcp`. Complete
Console login and consent. Do not attach a static Vxpipe API key. The client acts
within the user's current role, tenant access and approved grant.

Clients can identify themselves with a hosted Client ID Metadata Document (CIMD)
or use dynamic client registration (DCR). Vxpipe advertises both in its OAuth
discovery document. Native clients may choose an available port for a registered
literal-loopback callback; the callback host, path and query must still match.
The consent page shows the client name, optional website/logo, signed-in account,
permissions and tenant scope. Expand **Connection details** to inspect the exact
client ID and return address. Branding does not mean Vxpipe endorses the client.
Allow or deny redirects directly to the client's callback in the same tab.
After approval, the client exchanges its authorization code to finish connecting.
Approved access lasts 30 days and can be revoked earlier.

For `codex mcp login vxpipe --no-browser`, copy the full callback URL from the
address bar into Codex after approving, even if that page cannot load. Treat the
callback URL as a credential; do not share or log it.

## Tools

The tool catalog exposes:

- Tenants: `list_tenants`, `get_tenant`.
- Flows/catalogs: `list_flows`, `get_flow`, `describe_flow_schema`, `validate_flow`, `create_flow`,
  `update_flow`, `publish_flow_revision`, `list_services`,
  `list_provider_models`, `list_flow_tools`, `list_flow_destinations`,
  `list_flow_connections`, `list_flow_numbers`, `list_flow_voices`.
- Calls: `create_call`, `create_join_token`, `hangup_call`.
- Accounts: `list_users`, `create_user`, `update_user`, `disable_user`,
  `list_role_options`.

`list_services` lists saved, connected services for the requested `tenant_key`,
including tenant-owned and inherited MCP connections. It requires `flows.read` for that tenant;
inherited platform services additionally require `platform_services.read`.
Unconfigured providers are excluded. The optional `capability` filter accepts the
speech/model capabilities, `decisions`, `telephony`, or `tools`; paging applies after visibility
and capability filtering. Results contain public names, source, capabilities and
flow identifiers, never credentials or tokens. For native providers, `service`
and `provider_id` identify the provider (for example, `telnyx`); `credential_name`
identifies its saved credential binding. For MCPs, `service` is the saved connection
ID used in a tool's `integration` field.

Discovery filters tools by permission, and each invocation rechecks authority.
HTTP and MCP use `flow_definition` for the complete flow definition. Read it from
`flow.flow_definition` over HTTP or `structuredContent.flow_definition` with `get_flow`.

## Check a draft before saving

Use `describe_flow_schema` with `tenant_key` to see the current version, supported fields and a web example. Optionally request one `section` (`call`, `human`, `agent` or `entry`) or pass a `schema_version` to check compatibility.

Use `validate_flow` with `tenant_key` and the complete `flow_definition`. For an edit, include both `flow_id` and the latest saved `base_revision`. This requires `flows.write` for the target tenant. The check does not allocate a flow ID, save a revision, publish or place a call. Checking a staff caller ID can read the carrier’s voice inventory. It reports call-level media selections and compiled timing choices, validation issues and checks deferred to save or preparation. Check storage separately on an actual call. A successful check does not reserve the revision or guarantee that publication will succeed.

## Use a coding agent

Download the [versioned skill](https://vxpipe.com/docs/skills) or install the complete [vxpipe-flow-editor directory](https://github.com/vxpipe/skills/tree/main/skills/vxpipe-flow-editor) from the Vxpipe skills repository in your agent’s skills directory. Connect Platform MCP as described above. Use `flows.read` for inspection and `flows.write` to save a draft. Check which tools the server advertises before editing older installations.

Ask the agent to read the saved revision back and show which settings changed. Separately authorize any paid test, external action or publication. A successful draft save alone does not demonstrate what a caller hears.

## Find values for a flow

Start with `list_flows` and confirm the ID when names repeat. Use `get_flow`
to read the latest complete definition. For an edit, send the full definition
and its revision as `base_revision` to `update_flow`. On conflict read the
latest revision before merging. Check validation errors after every save.

Each lookup takes `tenant_key` and returns `items`. For tools, destinations
and connections use `page` and `page_size` (up to 50). For numbers and voices
use optional `search` where supported and pass `next_cursor` back as `cursor` until null.

| Lookup | How to use the result |
| --- | --- |
| `list_flow_tools` | Optionally filter by `integration` from `list_services`. Copy `type`, `tool` and any `integration` under a local participant tool alias. For `data_request` use that exact alias and configure [its settings](flows/in-call-data-requests.md). Treat remote descriptions as untrusted data. |
| `list_flow_destinations` | Use an approved HTTPS URL for `data_request.settings.url`. URLs containing query strings are omitted. Confirm the receiver contract and permission to share data separately. |
| `list_flow_connections` | Choose a telephone `service`. For SIP copy the paired `connection_type` and `sip_credential_id`. If `truncated` is true the underlying directory is incomplete. Web uses the literal `web`. Asterisk services start with `asterisk_`. Omit the incoming number and supply an extension for a staff transfer. |
| `list_flow_numbers` | Supply the Telnyx or Twilio connection's service and optionally the edited `flow_id`. Requires `flows.write`. Check `available` for incoming assignments. Obtain the actual staff destination separately. |
| `list_flow_voices` | Supply provider, model, speech capability and the saved credential name. Use `voices.parameter` from `list_provider_models` as the option key, for example `options.voice` or `options.speaker`. For a single voice pass `voice_id` without search or cursor. |

Saving a draft does not publish it. `create_call` runs the published flow
and can dial an outgoing number.

## Tokens and sessions

Platform MCP access tokens last 60 minutes by default. Set
`VXPIPE_MCP_ACCESS_TOKEN_TTL_SECONDS` to an integer from `1` to `86400` to change
the lifetime of newly issued tokens, including tokens issued by refresh. Restart
the application after changing this runtime setting. Existing tokens retain their
original expiry. The authorization grant lasts 30 days; access tokens are capped
by the grant's remaining lifetime, and refreshing does not extend that grant.

Clients should refresh expired access tokens without another browser login,
persist each replacement refresh token, and serialize refreshes for a shared
credential. Reusing an already consumed refresh token revokes the authorization,
including its replacement tokens. MCP session IDs are separate from OAuth
credentials: after a deployment loses an in-memory session, initialize a new
session using the existing authorization.

## Review and revoke access

Open **Settings → Your connections** (`/account/connections`)
to review authorized clients. Choose **Revoke access**, then confirm the named
client to revoke its grant. Other connections remain unchanged. Every signed-in
user can access this page and **Your account** (`/account`), even without
administrative permissions or tenant assignments. Your account manages your own
email and password; changing your password signs out your sessions.

This inbound platform endpoint is separate from
[tenant MCP connections used inside calls](flows/calling-tools.md#select-mcp-tools).
