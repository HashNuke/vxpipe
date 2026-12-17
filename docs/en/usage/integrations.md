---
title: Integrations and credentials
description: Connect AI, speech, telephony and MCP services for a tenant or the installation.
sidebar:
  order: 6
---

Select **Services** in a tenant's navigation to open its **Integrations** page.
It shows connected integrations, the **AI models** and **Telephony** categories,
and a search of the public directory. Superadmins and platform service writers
manage shared connections the same way from the installation's **Services**. Tenants can use shared platform connections for native AI, telephony and custom MCP servers.

Opening **Connected integrations** uses local connections and cached categories.
If the cache is empty or expired, only **AI models** and **Telephony** appear
under **Categories**. Select **Refresh categories** beside the heading to fetch
the latest categories without reloading your connections. Browsing or searching
also loads missing categories. Console caches categories for up to 24 hours by default.

## Native AI, speech and telephony

Choose a provider, enter its credential fields, optionally **Test**, then **Save**.
Testing performs a bounded provider check where supported and does not save.
Saving validates the credential shape and encrypts it; it does not prove upstream
authorization. A provider without a safe test can still be saved.

Listings return masked metadata. Replacing credentials updates the existing
connection identity; it does not reveal the old secret. A tenant override takes
precedence over a platform binding by presence. An invalid tenant override fails
instead of silently using the platform account.

Select models and voices in the flow. A provider's presence in the public
directory is not sufficient for execution: the installed Vxpipe adapter and its
capability catalog determine supported options.

For trusted source-host provisioning, the CLI accepts secrets through protected
stdin, for example:

```shell
mix vxpipe.provider_credential.provision \
  --tenant TENANT_KEY --provider google < protected-google-credential.json
mix vxpipe.provider_credential.list --tenant TENANT_KEY
```

The Google input is `{"api_key":"REPLACE_WITH_PROVIDER_KEY"}`. Keep the actual
file outside source control, restrict its permissions and remove it when no
longer needed. CLI default bindings and Console-created binding names can differ;
select the intended saved credential rather than assuming an arbitrary name.

## Data request webhooks

Configure a webhook in the flow editor, on the agent that needs the data.
Vxpipe sends a signed webhook to your service. Your service sends the
decision back to Vxpipe in a separate HTTP request.

### Register the receiver

1. Open the agent's [Data request tool](flows/in-call-data-requests.md).
   Enter an HTTPS URL such as `https://crm.example.com/lookup`. Omit
   credentials and fragments. Vxpipe checks the resolved addresses on each
   delivery and rejects private networks, loopback and redirects.
2. Review the sections the agent can read and choose **Save tool**.
   See [Webhook updates](flows/in-call-data-requests.md#webhook-updates)
   for the fields the receiver can change.
3. For a new URL, **Save tool** closes the editor and shows the **Callback
   token** in the **Tools** tab. Copy it into your receiver before dismissing
   it or leaving the tab. Use it to [send the decision](platform-api.md#respond-to-a-data-request).
   If you lose the token, rotate it and update all receivers using this URL.
4. Edit the tool and choose **Manage credentials** to copy the **Endpoint ID**.
   Copy the **Tenant public key** from **Tenant Settings → Webhook signing**
   or **Manage credentials**. Configure both values in the receiver before
   accepting deliveries. Vxpipe keeps the private signing key.

Each registered URL in a tenant has its own endpoint ID and callback token.
The flow stores only the URL. Saving or publishing a flow does not rotate
the token. Other flows using the same URL in that tenant reuse it. Discarding
a draft leaves the registration intact. Managing credentials requires
permission to manage tenant services.

### Verify a delivery

The request is an HTTP POST with a JSON body. A browser call might produce
the following lookup.

```json
{
  "request_id": "84c6848e-dab5-4807-92e2-d38fb3b41cdb",
  "tenant": "support_example1",
  "call_id": "04deac3d-432a-46b4-bba3-293eefb30de0",
  "expires_at": "2026-12-16T12:33:00Z",
  "flow": {"flow_id": "123", "name": "Intake", "published_version": 2},
  "agent": {"participant_id": "part_AwQFBgcICQoLDA0ODxAREg"},
  "caller": {
    "participant_id": "part_FBUWFxgZGhscHR4fICEiIw",
    "messages": ["Please check my account."]
  },
  "variables": {
    "crm_info": {"revision": 0, "value": {"acquired": null}},
    "customer": {"revision": 0, "value": null}
  }
}
```

The flow is the publication selected for this call. Phone calls may also
include a reported `caller.phone_number` or `caller.name`. Treat caller ID
and caller statements as unverified. Messages are in order and limited to
those visible to the requesting agent. The webhook excludes raw audio,
prompts, tool traces and private transfer briefings. Vxpipe refuses an
incomplete export if the caller context exceeds 128 messages or 64 KiB,
or if the encoded body exceeds 256 KiB. Keep payloads out of routine logs.

Use a [Standard Webhooks v2a](https://github.com/standard-webhooks/standard-webhooks/blob/main/spec/standard-webhooks.md)
verifier with the configured endpoint ID and tenant public key. Never
take either from an incoming request. Binding the endpoint ID to the
signature prevents replaying a delivery at another URL in the same tenant.

1. Retain the exact request bytes. Require one each of `webhook-id`,
   `webhook-timestamp` and `webhook-signature`. Check the Unix timestamp
   in seconds against your clock. The example allows five minutes of skew.
2. Verify before parsing JSON. The signed value is the raw SHA-256 digest
   of `endpoint_id.webhook-id.webhook-timestamp.` followed by the exact
   body bytes. Verify at least one space-separated `v2a,` signature with
   Ed25519. The signature after the comma and the public key after
   `whpk_` use standard Base64. Reject missing or invalid signatures.
3. Check that the signed tenant is the one you expect, that `request_id`
   equals `webhook-id` and that `expires_at` is still in the future.
4. Save the job durably before returning a small 2xx acknowledgement.
   Deduplicate by destination and request ID. Keep the body digest and
   result so a repeat delivery cannot repeat a business operation. Reject
   reuse of the ID with a different body.
5. Send the result to the [data request endpoint](platform-api.md#respond-to-a-data-request)
   on your configured Vxpipe origin before expiry. The webhook acknowledgement
   alone leaves the agent waiting.

Vxpipe can make up to three deliveries within the same request window.
Transient network failures, HTTP 429 and 5xx can trigger retries after
roughly one and two seconds with jitter. Each attempt reuses the body and
ID and signs them with a fresh timestamp. Keep responses under 64 KiB
and headers under 16 KiB. A successful response stops redelivery.

Try the [local example receiver](../../../examples/data_requests/README.md)
with synthetic calls. Its test runs an HTTP exchange without real credentials.
The example keeps its deduplication records in memory.

### Rotate or disable credentials

Use **Tenant Settings → Webhook signing** to rotate or retire signing keys.
For URL-specific actions, edit the agent's `data_request` tool and choose
**Manage credentials** under **Webhook URL**. Signing controls are also
available there for service managers without access to Tenant Settings.

- **Rotate tenant signing key** affects every receiver in this tenant.
  Vxpipe signs new deliveries with the current and previous keys. Update
  every receiver with the current public key, confirm verification and
  choose **Retire previous key**. Remove the old public key from receivers.
  Finish this step before rotating again. Callback tokens stay valid.
- **Rotate callback token** immediately revokes the old token for this exact
  URL. Copy the replacement into the receiver. This affects every agent
  using that URL. The signing key stays the same.
- **Disable webhook** stops delivery and revokes callbacks for this URL,
  including outstanding requests. Before the next call, save the tool
  with an active URL, update the receiver, review sharing and republish
  affected flows.

### Upgrading from shared signing secrets

Existing tenants get their own signing keys during migration. The sender
switches to v2a. Update older HMAC receivers with the endpoint ID, tenant
public key and an asymmetric verifier before resuming calls. The callback
token and URL stay the same. A v1-only receiver will reject new deliveries.

## Connect an MCP

To share one upstream account across all tenants, open **Platform Services** with platform service write access and choose **Connect other MCP**. For a tenant-specific account, choose **Connect tenant account** on the inherited row in that tenant’s Services page. The form fills in the same MCP server URL. Tenant service writers manage their own account, while platform service writers manage the shared account.

For Todoist, enter `https://ai.todoist.net/mcp`. After discovery, use **OAuth - CIMD**, choose **Connect**, and sign in to the Todoist account whose tools the connection should expose.

Tenant Services also offers listed MCPs. A custom connection needs the full
MCP endpoint, including its path. Do not put tokens in the URL. Endpoint preflight
checks available authentication metadata; it does not invoke a business tool.

Supported connection methods include anonymous access, bearer token, Basic,
validated custom headers and supported OAuth flows. Anonymous mode is an explicit
choice, never a fallback after authentication failure.

For OAuth, complete the provider's browser authorization. CIMD identifies the
installation through its client metadata URL; DCR registers a client; neither
replaces the user's consent. A provider may instead require a manually registered
client. Use the form's advertised setup method and save a public HTTPS
Installation URL before these flows.

After credentials are saved or OAuth succeeds, Vxpipe initializes the MCP and
discovers its tools. A token alone is not readiness. A connected server may
legitimately expose no tools. Test the actual operation you need: discovering a
booking tool does not prove the authorized account can make a booking.

An active tenant connection takes precedence over a platform connection for the same normalized endpoint. Disconnect the tenant connection to make the platform connection available again. Flow selections refer to a particular saved connection. When switching accounts, select the tools from the effective connection and prepare a fresh call.

## Catalogs and refresh

Each saved connection has its own PostgreSQL catalog cache. Two tenants connected
to the same server may see different tools because their upstream accounts have
different permissions. Catalogs are not shared by endpoint or directory entry.

Use **Refresh tools** for an immediate refresh. Background jobs also refresh stale
catalogs: the default expiry is one hour, with a sweep every minute. Scheduling
within the last 30 minutes suppresses another job; after that window a stale
catalog is eligible again unless matching work is still queued/running/retryable.
These intervals are [application settings](operations.md#application-settings).

A failed refresh keeps the last complete catalog and its old freshness time.
New tools are not automatically added to an agent. Select them explicitly and
prepare a fresh call after relevant catalog changes.

## Reconnect and disconnect

To change the account on a connected OAuth MCP, open **Manage**, select **Edit** beside **Authentication**, then choose **Continue to sign in** and authorize the account you want to use. For a saved token or password, open the same editor, enter the new values, and choose **Save changes**. **Cancel changes** discards your edits.

Listed duplicates reopen the existing connection. Disconnect revokes the saved
authorization and removes its usable secrets/catalog while retaining its identity.
An explicit reconnect with fresh authorization restores that identity, so a
published flow can use it again with a newly prepared call.

Old prepared generations remain invalid. An already submitted external tool may
still finish; disconnect cannot undo an action accepted by the remote service.
Later submissions must resolve current authorization and fail after revocation.

Directory outages do not erase saved connections. Connected inventory and built-in
native services remain available, and tenant operators can still configure a custom
MCP. An unavailable connection-status read is shown as unknown, not as permission
to create a duplicate.

See [Calling tools](flows/calling-tools.md#select-mcp-tools) to select tools for a participant, and [Configuring telephony and models](flows/telephony-and-models.md) to use a connected AI or telephony service in a flow.

In a saved MCP connection, the **Authentication** tab shows a fixed mask for each saved credential. Basic authentication shows a username and password. Bearer authentication shows a token. Custom headers have numbered masks, and listed API-key integrations show an API key. OAuth shows the saved client credentials and tokens available for that grant. Anonymous connections have no credential rows. The API returns field identifiers for these masks. Secret values, partial values, and custom header names stay private.
