---
title: Configuration and operations
description: Deployment settings, installation settings, maintenance and recovery.
sidebar:
  order: 10
---

VxPipe has three configuration layers:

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

Start with [`env.sample`](../../../env.sample) for a fresh production installation.
Replace each active `TODO`. Commented lines show optional settings with their
defaults or a `TODO` for values you supply. Leave unused settings commented
out. For local development, let `bin/setup` manage your checkout’s `.env`.
For [Railway](install/railway.md#set-environment-variables), use service
variables and references instead of uploading the sample.

| Variable | Meaning |
| --- | --- |
| `VXPIPE_DB_URL` or `DATABASE_URL` | PostgreSQL URL. Required for hosted tenant operation. `VXPIPE_DB_URL` wins. |
| `VXPIPE_DB_POOL_SIZE` or `DB_POOL_SIZE` | Positive pool size; default `10`. The prefixed value wins, including over `pool_size` in the URL. |
| `VXPIPE_PROXY_MODE` | Defaults to `loopback`, which accepts HTTPS forwarding from localhost. Use [`managed`](install/railway.md#configure-the-public-url) only behind a trusted proxy that replaces `X-Forwarded-Proto` and `X-Real-IP`. |
| `VXPIPE_SETUP_TOKEN` | Required for fresh production setup. Use a random token of at least 32 bytes without surrounding whitespace. Enter it in **Setup token** on the account step, then remove the variable and redeploy. |
| `APP_HOST` | Hostname only, such as `voice.example.com`, without a scheme, port or path. Required in production. Non-loopback hosts advertise HTTPS; TLS is terminated by the hosting proxy. |
| `PORT` | Internal HTTP port from `1` to `65535`. Defaults to `4000`. Public production hosts bind on all IPv4 interfaces. |
| `SECRET_KEY_BASE` | Stable random signing secret, at least 64 bytes. Required in production and for a non-loopback development listener. |
| `VXPIPE_ENCRYPTION_KEY` | Required with PostgreSQL. Supply 32 random bytes encoded as exactly 64 hex characters. Generate once with `openssl rand -hex 32`. |
| `VXPIPE_ROOM_SAMPLE_RATE` | Internal mono PCM rate for newly prepared rooms. Set `16000` for 16 kHz (default) or `48000` for 48 kHz. Both use 20 ms frames. To roll back, set `48000` and restart the release. Previously prepared calls and recordings retain their original format. |
| `VXPIPE_WRITE_TELEPHONY_CONNECTION_TYPES` | Leave unset during a rolling upgrade. After all readers support connection types, set to `true` and restart writers to pin the connection type and configuration revision in new call plans. Unsetting it restores legacy writes. Keep compatible readers for existing extended plans. |
| `TELEPHONY_HOST` | Optional explicit HTTPS callback/media origin, including a mount prefix when needed. Overrides the Installation URL for telephony. |
| `MORSE_CODE_API_BASE_URL` | Optional trusted HTTPS origin for a self-hosted MorseCode API. |
| `VXPIPE_SIP_TRUNKS`, `VXPIPE_ASTERISK_SERVERS` | Optional JSON arrays. See [SIP trunks](flows/sip.md) and [Asterisk servers](flows/asterisk.md) for examples. |
| `VXPIPE_TELNYX_SIP_G722`, `VXPIPE_ASTERISK_G722` | Both default to `true`. Set the relevant flag to `false` to disable G.722. |
| `VXPIPE_MCP_ACCESS_TOKEN_TTL_SECONDS` | Integer from `1` to `86400` seconds, default `3600`. The remaining authorization grant lifetime caps the token lifetime. |
| `VXPIPE_MCP_RESOURCE_URL` | Optional explicit resource audience for inbound platform MCP; defaults to the public origin plus `/mcp`. |
| `VXPIPE_GUARDRAIL_EVALUATION_TIMEOUT_MS` | Maximum time for one Guardrails evaluation, including its HTTP retry. Defaults to `2000` milliseconds. |
| `VXPIPE_GUARDRAIL_RESPONSE_TIMEOUT_MS` | Maximum elapsed time for a guarded response, starting when the agent begins handling it. Generation, checks and rewrites share this budget. Defaults to `30000` milliseconds. An earlier command or model timeout applies first. |
| `VXPIPE_S3_URL_STYLE` | Custom endpoints use `path` by default. Choose `virtual` to address the bucket as a subdomain, as required by Railway Buckets. |
| `STORAGE_BUCKET` | Optional shared S3 bucket for recordings and call-detail publications. Requires persistence. |
| `AWS_REGION` | Object-storage region; defaults to `us-east-1`. Use `auto` for Cloudflare R2. |
| `AWS_ENDPOINT_URL` | Optional S3-compatible endpoint URL, such as `https://storage.example.com`. Use an HTTP(S) origin without a bucket, credentials, path, query or fragment. Omit for AWS S3. |
| `AWS_ENDPOINT_URL_S3` | S3-specific endpoint URL. Takes precedence over `AWS_ENDPOINT_URL`; an empty value falls back to the global endpoint. |
| `AWS_ACCESS_KEY_ID`, `AWS_SECRET_ACCESS_KEY`, `AWS_SESSION_TOKEN` | Optional object-storage credentials. Otherwise ExAws uses its credential chain. Session token is needed only for temporary credentials. |

Console fetches the public integrations directory from `https://directory.vxpipe.com`.
Allow outbound HTTPS to this host if you restrict network access.

See [Guardrails](flows/guardrails.md#time-and-concurrency-limits) for how the two Guardrails timeouts interact.

For Cloudflare R2, set `AWS_ENDPOINT_URL_S3` to
`https://<ACCOUNT_ID>.r2.cloudflarestorage.com`, `AWS_REGION` to `auto`, and
`STORAGE_BUCKET` to the bucket name. Use the bucket's R2 S3 access key and secret.
The endpoint is the account's S3 API URL, without a bucket path.

Generate each secret independently with `openssl rand -hex 32`. The signing
key, installation key and setup token must all be different. Keep the signing
and installation keys stable across deployments.

Use the same installation key on every replica. On first startup VxPipe
creates a data key and stores it encrypted in PostgreSQL. Tenant webhook
signing keys and saved credentials use these data keys. A missing or
incorrect installation key prevents database-backed startup. A new key
cannot open an existing database. Keep a separate protected backup.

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

## Development settings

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

## Rotate data keys

Keep the installation key stable. Data-key rotation changes encryption at
rest and preserves external API keys, webhook public keys and signing versions.

Run the following inside the release container with its existing environment.
The commands use PostgreSQL directly. Keep the JSON events in a protected
operator log. They include key IDs and counts. A failure exits nonzero.

1. Back up PostgreSQL. Confirm all replicas are on the same release and
   installation key. Run `bin/keys verify` and `bin/keys status`. Record the
   current `active` ID as `OLD_ID`.
2. Run `bin/keys rotate OLD_ID` once, substituting that ID. A stale ID is
   rejected. After an interrupted command check status before retrying.
   Readers refresh within five seconds or on a miss. PostgreSQL rejects
   stale encrypted writes. Retry those operations after refresh.
3. Preview counts with `bin/keys reencrypt --dry-run`. Run
   `bin/keys reencrypt 100` repeatedly. Each transaction processes at most
   the requested size (1–500) per group of providers, MCP connections,
   webhook keys and SIP logins. Locked rows are skipped and remain counted.
   Retry failed batches after correcting errors. A zero processed count
   alone does not mean all rows were updated.
4. Run `bin/keys prune 100` to remove claimed or expired OAuth attempts.
   Allow pending authorizations to complete or expire. Check status again.
   Every table must show zero references to the old ID. Investigate any
   residual destination credentials before continuing.
5. Drain outstanding work that used the old key. Run `bin/keys verify`,
   then `bin/keys retire OLD_ID`. Active and referenced keys cannot be
   retired. Run verification again and back up the new state. At most
   32 data keys may coexist.

For an unreadable keyring, stop and check the database and installation
key against the matching protected backups. Restore both into isolation
and run `bin/keys verify` before reopening traffic. Never clear the key
table or generate a replacement key for an existing database.

There is no in-place installation key replacement command. If the root
leaks, isolate the installation, rotate upstream credentials and webhook
trust, and provision a clean installation with independent secrets.
Rotating data keys alone cannot protect previously exposed backups.

## Backup, restart and retention

Back up PostgreSQL, object storage and the installation key through their respective host
mechanisms. Keep the installation key recoverable separately from database backups. A
restore drill must verify decryption and artifact access as well as table recovery.
There is no packaged automated backup/restore procedure yet.

Live room state and provider sessions are not durable. Drain calls before planned
replacement; a database backup cannot restore an interrupted audio conversation.
Durable cancellation/terminal evidence prevents cleanup from pretending that an
unknown outcome completed successfully.

Whole-call retention/deletion is still an unfinished milestone. Oban job-history
pruning is not call-data retention. Do not assume old calls, recordings or OAuth
attempts are all removed by the catalog maintenance sweep.
