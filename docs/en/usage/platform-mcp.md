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
- Flows/catalogs: `list_flows`, `get_flow`, `create_flow`,
  `update_flow`, `publish_flow_revision`, `list_services`,
  `list_provider_models`.
- Calls: `create_call`, `create_join_token`, `hangup_call`.
- Accounts: `list_users`, `create_user`, `update_user`, `disable_user`,
  `list_role_options`.

`list_services` lists saved, connected services for the requested `tenant_key`,
including tenant-owned and inherited MCP connections. It requires `flows.read` for that tenant;
inherited platform services additionally require `platform_services.read`.
Unconfigured providers are excluded. The optional `capability` filter accepts the
speech/model capabilities, `telephony`, or `tools`; paging applies after visibility
and capability filtering. Results contain public names, source, capabilities and
flow identifiers, never credentials or tokens. For native providers, `service`
and `provider_id` identify the provider (for example, `telnyx`); `credential_name`
identifies its saved credential binding. For MCPs, `service` is the saved connection
ID used in a tool's `integration` field.

Discovery filters tools by permission, and each invocation rechecks authority.
MCP uses `flow_definition` where HTTP uses `source`; both reach the same
authoring workflow.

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
