---
title: Configuration
description: Deployment variables, application settings and tenant configuration.
sidebar:
  order: 4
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
| `APP_HOST` | Public hostname, without scheme/path. Required in production. Non-loopback hosts advertise HTTPS; TLS is terminated by the hosting proxy. |
| `PORT` | Internal HTTP port; default `4000`. Public production hosts bind on all IPv4 interfaces. |
| `SECRET_KEY_BASE` | Stable random signing secret, at least 64 bytes. Required in production and for a non-loopback development listener. |
| `VXPIPE_CREDENTIAL_KEY_ID` | ID of the active credential encryption key. |
| `VXPIPE_CREDENTIAL_KEYS` | JSON object mapping immutable key IDs to base64-encoded 32-byte random keys. Include older keys while stored data still needs them. |
| `VXPIPE_ROOM_SAMPLE_RATE` | Internal mono PCM rate for newly prepared rooms. Set `16000` for 16 kHz (default) or `48000` for 48 kHz. Both use 20 ms frames. To roll back, set `48000` and restart the release. Previously prepared calls and recordings retain their original format. |
| `TELEPHONY_HOST` | Optional explicit HTTPS callback/media origin, including a mount prefix when needed. Overrides the Installation URL for telephony. |
| `VXPIPE_MCP_RESOURCE_URL` | Optional explicit resource audience for inbound platform MCP; defaults to the public origin plus `/mcp`. |
| `VXPIPE_INTEGRATIONS_DIRECTORY_ORIGIN` | Optional HTTPS origin for the public integration directory. Normally use the bundled default. |
| `VXPIPE_GUARDRAIL_EVALUATION_TIMEOUT_MS` | Maximum time for one Guardrails evaluation, including its HTTP retry. Defaults to `2000` milliseconds. |
| `VXPIPE_GUARDRAIL_RESPONSE_TIMEOUT_MS` | Maximum elapsed time for a guarded response, starting when the agent begins handling it. Generation, checks and rewrites share this budget. Defaults to `30000` milliseconds. An earlier command or model timeout applies first. |
| `STORAGE_BUCKET` | Optional shared S3 bucket for recordings and call-detail publications. Requires persistence. |
| `AWS_REGION` | Object-storage region; defaults to `us-east-1`. Use `auto` for Cloudflare R2. |
| `AWS_ENDPOINT_URL` | Optional S3-compatible endpoint URL, including `http://` or `https://`. Omit for AWS S3. |
| `AWS_ENDPOINT_URL_S3` | S3-specific endpoint URL. Takes precedence over `AWS_ENDPOINT_URL`; an empty value falls back to the global endpoint. |
| `AWS_ACCESS_KEY_ID`, `AWS_SECRET_ACCESS_KEY`, `AWS_SESSION_TOKEN` | Optional object-storage credentials. Otherwise ExAws uses its credential chain. Session token is needed only for temporary credentials. |

Each participant activation limits concurrent Guardrails requests using the agent runtime's
`maximum_pending_requests` setting (default `4`, minimum `2` for Guardrails). This allows
speech and transfer checks to run together. A cancelled request that already reached the
provider still occupies a slot until its worker finishes. When all slots are occupied,
a new check fails before sending a provider request.

For Cloudflare R2, set `AWS_ENDPOINT_URL_S3` to
`https://<ACCOUNT_ID>.r2.cloudflarestorage.com`, `AWS_REGION` to `auto`, and
`STORAGE_BUCKET` to the bucket name. Use the bucket's R2 S3 access key and secret.
The endpoint is the account's S3 API URL, without a bucket path.

Both encryption variables must be supplied together. Omitting both permits
credential-free operation, but saved secrets cannot be provisioned or resolved.
Never replace key bytes under an existing ID. Back up the keyring separately
from PostgreSQL; losing it makes encrypted credentials unrecoverable.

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

`VXPIPE_DEV_TENANT` selects a provisioned tenant for the managed voice playground.
`VXPIPE_DEV_TLS`, `VXPIPE_DEV_TLS_CERTFILE` and `VXPIPE_DEV_TLS_KEYFILE` control local
TLS. To use a self-hosted MorseCode API, set `MORSE_CODE_API_BASE_URL` to its
trusted origin, enable the provider in **Installation → Diagnostics**, and enter
that origin as the connection’s **Base URL**. The hosted service uses
`https://morsecode.vxpipe.com/`.

`bin/dev` loads the checkout's ignored `.env`; direct Mix commands do not. See
[Development workflow](../development/local-development.md).
