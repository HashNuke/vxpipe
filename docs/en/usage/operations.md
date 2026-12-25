---
title: Configuration and operations
description: Deployment settings, installation settings, maintenance and recovery.
sidebar:
  order: 10
---

Vxpipe has three configuration layers:

| Layer | Use it for |
| --- | --- |
| Deployment environment | Database connection, public hostname, signing/encryption secrets and object storage. |
| Elixir application configuration | Runtime limits, queues, refresh intervals and enabled host integrations. |
| Console and flows | Accounts, Installation URL, saved provider credentials, models, voices, tools and tenant call behavior. |

Provider API keys belong in saved connections. They are not global deployment
variables. The environment is read centrally in
[`config/runtime.exs`](../../../config/runtime.exs); defaults and internal limits
live in [`config/config.exs`](../../../config/config.exs).

## Deployment settings

| Variable | Meaning |
| --- | --- |
| `VXPIPE_DB_URL` or `DATABASE_URL` | PostgreSQL URL. Required for hosted tenant operation. `VXPIPE_DB_URL` wins. |
| `VXPIPE_DB_POOL_SIZE` or `DB_POOL_SIZE` | Positive pool size; default `10`. The prefixed value wins, including over `pool_size` in the URL. |
| `VXPIPE_PROXY_MODE` | Defaults to `loopback`. Use [managed](install/railway.md#configure-the-public-url) only behind a trusted proxy that replaces `X-Forwarded-Proto` and `X-Real-IP`. |
| `VXPIPE_SETUP_TOKEN` | Optional random first-account proof of at least 32 bytes without surrounding whitespace. Set before exposing a fresh database. |
| `APP_HOST` | Public hostname, without scheme/path. Required in production. Non-loopback hosts advertise HTTPS; TLS is terminated by the hosting proxy. |
| `PORT` | Internal HTTP port; default `4000`. Public production hosts bind on all IPv4 interfaces. |
| `SECRET_KEY_BASE` | Stable random signing secret, at least 64 bytes. Required in production and for a non-loopback development listener. |
| `VXPIPE_CREDENTIAL_KEY_ID` | ID of the active credential encryption key. |
| `VXPIPE_CREDENTIAL_KEYS` | JSON object mapping immutable key IDs to base64-encoded 32-byte random keys. Include older keys while stored data still needs them. |
| `VXPIPE_ROOM_SAMPLE_RATE` | Internal mono PCM rate for newly prepared rooms. Set `16000` for 16 kHz (default) or `48000` for 48 kHz. Both use 20 ms frames. To roll back, set `48000` and restart the release. Previously prepared calls and recordings retain their original format. |
| `VXPIPE_WRITE_TELEPHONY_CONNECTION_TYPES` | Leave unset during a rolling upgrade. After all readers support connection types, set to `true` and restart writers to pin the connection type and configuration revision in new call plans. Unsetting it restores legacy writes. Keep compatible readers for existing extended plans. |
| `TELEPHONY_HOST` | Optional explicit HTTPS callback/media origin, including a mount prefix when needed. Overrides the Installation URL for telephony. |
| `VXPIPE_MCP_RESOURCE_URL` | Optional explicit resource audience for inbound platform MCP; defaults to the public origin plus `/mcp`. |
| `VXPIPE_INTEGRATIONS_DIRECTORY_ORIGIN` | Optional HTTPS origin for the public integration directory. Normally use the bundled default. |
| `VXPIPE_GUARDRAIL_EVALUATION_TIMEOUT_MS` | Maximum time for one Guardrails evaluation, including its HTTP retry. Defaults to `2000` milliseconds. |
| `VXPIPE_GUARDRAIL_RESPONSE_TIMEOUT_MS` | Maximum elapsed time for a guarded response, starting when the agent begins handling it. Generation, checks and rewrites share this budget. Defaults to `30000` milliseconds. An earlier command or model timeout applies first. |
| `VXPIPE_S3_URL_STYLE` | Custom endpoints use `path` by default. Choose `virtual` to address the bucket as a subdomain. |
| `STORAGE_BUCKET` | Optional shared S3 bucket for recordings and call-detail publications. Requires persistence. |
| `AWS_REGION` | Object-storage region; defaults to `us-east-1`. Use `auto` for Cloudflare R2. |
| `AWS_ENDPOINT_URL` | Optional S3-compatible endpoint URL, including `http://` or `https://`. Omit for AWS S3. |
| `AWS_ENDPOINT_URL_S3` | S3-specific endpoint URL. Takes precedence over `AWS_ENDPOINT_URL`; an empty value falls back to the global endpoint. |
| `AWS_ACCESS_KEY_ID`, `AWS_SECRET_ACCESS_KEY`, `AWS_SESSION_TOKEN` | Optional object-storage credentials. Otherwise ExAws uses its credential chain. Session token is needed only for temporary credentials. |

See [Guardrails](flows/guardrails.md#time-and-concurrency-limits) for how the two Guardrails timeouts interact.

For Cloudflare R2, set `AWS_ENDPOINT_URL_S3` to
`https://<ACCOUNT_ID>.r2.cloudflarestorage.com`, `AWS_REGION` to `auto`, and
`STORAGE_BUCKET` to the bucket name. Use the bucket's R2 S3 access key and secret.
The endpoint is the account's S3 API URL, without a bucket path.

Set both encryption variables before creating a tenant or migrating an
existing installation. The migration generates a signing key for each
tenant and encrypts the private key with this keyring. New tenants get a
key in the same transaction that creates the tenant. If the encryption
key is unavailable, tenant creation or backfill fails. Configure receivers
for [asymmetric webhook verification](integrations.md#upgrading-from-shared-signing-secrets)
before accepting data requests. Drain calls and pause tenant creation on
older versions during the migration.

Never replace key bytes under an existing ID. Back up the keyring separately
from PostgreSQL. Losing it makes encrypted credentials unrecoverable.

Empty database settings are treated as absent. Invalid selected values fail
startup instead of silently using a lower-priority alias. Development/test
checkout defaults come from `bin/setup`; production must supply its own settings.

## Installation URL

During first account setup, save the canonical public origin, such as
`https://voice.example.com`. Superadmins can edit it under **Settings →
Installation** (`/platform/installation`). Public HTTP is rejected; loopback HTTP
is allowed for local development.

This saved origin supplies carrier callback/media addresses and MCP OAuth
metadata. It does not configure DNS, TLS, listeners or provider dashboards.
Deployment overrides above retain precedence. Request headers never establish
the installation's identity.

Other application instances normally observe a change within 30 seconds plus
the bounded read time. Existing carrier legs retain their initialized URL;
new legs use the current setting. Keep an old origin reachable until those calls
end, update carrier-dashboard webhooks, and reconnect affected OAuth clients.

## Application settings

These are application configuration, not environment variables:

| Setting | Current default |
| --- | --- |
| `:vxpipe_calls, :mcp_catalog_refresh` | Catalog expiry `3_600` seconds; scheduling suppression `1_800` seconds; batch size `100`. |
| Persistence Oban queues | `maintenance: 1`, `mcp_catalog: 4`; catalog sweep every minute. |
| `:vxpipe_calls, :mcp_catalog_discovery_timeout_ms` | `10_000` ms. |
| `:vxpipe_persistence, :mcp_catalog_worker_timeout_ms` | `30_000` ms. |
| Calls `:call_duration` | Maximum call duration `1_800_000` ms, with tenant overrides. |
| Engine `:call_lifecycle` | Readiness timeout `30_000` ms; idle timeout `15_000` ms. |
| Engine `:agent_runtime` | Tool timeout `30_000` ms; at most four simultaneous tool invocations. |

Change these through the owning application's configuration and restart the host
as required. See [Agent runtime](../development/agents-and-mcp.md) for scheduling
and lifecycle semantics. Flows select supported provider/model/voice options;
they cannot set transport URLs, authentication headers or arbitrary modules.

## Development-only settings

`VXPIPE_DEV_TLS`, `VXPIPE_DEV_TLS_CERTFILE` and `VXPIPE_DEV_TLS_KEYFILE` control local
TLS. To use a self-hosted MorseCode API, set `MORSE_CODE_API_BASE_URL` to its
trusted origin, enable the provider in **Installation → Diagnostics**, and enter
that origin as the connection’s **Base URL**. The hosted service uses
`https://morsecode.vxpipe.com/`.

`bin/dev` loads the checkout's ignored `.env`; direct Mix commands do not. See
[Development workflow](../development/local-development.md).

## Health check

`GET /healthz` returns `200 ok` when the HTTP handler is running. It does not query
PostgreSQL, validate provider credentials or establish media readiness. Check
login, a saved-resource read and an actual call separately after configuration
or deployment changes.

## MorseCode API provider

To make MorseCode API available in onboarding and integrations, open
**Installation → Diagnostics**, check **Enable MorseCode provider**, and select
**Save changes**. New installations keep this option off. To connect the hosted
service, enter `https://morsecode.vxpipe.com/` in the **Base URL** field.

## MCP catalog maintenance

Oban uses the application's PostgreSQL database. Its maintenance sweep selects
stale connected records; catalog workers open temporary sessions, discover all
pages and conditionally save a complete snapshot.

- `refreshed_at` advances only after a successful complete catalog publication,
  including a valid empty or unchanged catalog.
- `refresh_scheduled_at` advances only when a new job is committed.
- A recent scheduling timestamp suppresses duplicates for 30 minutes by default.
  A matching unfinished job also suppresses another enqueue after that window.
- Failed refreshes retain the last complete catalog and old freshness time.
  Replacement/disconnect prevents obsolete jobs from publishing results.

Inspect Oban's job/attempt state when work remains stale. Repeated authorization
failure needs reconnect; queue retries cannot grant missing access. Queue
concurrency is per node. Configure expiry/cadence in application settings, not
new environment variables.

## Rotate the installation encryption key

This changes encryption at rest. External API keys, tenant webhook public
keys and signing versions stay the same.

1. Add the new key to every reader while retaining the old active write key.
2. Switch every writer to the new key ID, retaining both decrypt keys. Restart
   instances whose repository context captured the old keyring.
3. Drain operations that captured old key material, including in-flight OAuth
   renewal. Then run bounded batches from the trusted source host:

```shell
mix vxpipe.provider_credential.reencrypt --batch-size 100
mix vxpipe.mcp_credential.reencrypt --batch-size 100
mix vxpipe.webhook_key.reencrypt --batch-size 100
mix vxpipe.mcp_oauth.prune --batch-size 100
```

4. Repeat until provider, MCP and tenant webhook stores each report an empty
   `remaining_by_key`. Inspect the prune command's `pending_by_key`.
   Retain old keys until pending OAuth attempts are
   claimed or expired and removed. A zero count from one store is insufficient.
5. Remove the old key only after all writers/operations have switched, then
   restart and verify credential reads with the new key alone.

Re-encryption includes revoked rows and preserves identity/version/status. A
failed batch commits no partial replacement. Never change bytes under an existing
key ID. Packaged equivalents of these Mix commands remain delivery work.

## Backup, restart and retention

Back up PostgreSQL, object storage and the keyring through their respective host
mechanisms. Keep the keyring recoverable separately from database backups. A
restore drill must verify decryption and artifact access as well as table recovery.
There is no packaged automated backup/restore procedure yet.

Live room state and provider sessions are not durable. Drain calls before planned
replacement; a database backup cannot restore an interrupted audio conversation.
Durable cancellation/terminal evidence prevents cleanup from pretending that an
unknown outcome completed successfully.

Whole-call retention/deletion is still an unfinished milestone. Oban job-history
pruning is not call-data retention. Do not assume old calls, recordings or OAuth
attempts are all removed by the catalog maintenance sweep.
