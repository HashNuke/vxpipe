---
title: Install on Railway
description: Deploy VxPipe with PostgreSQL and a public HTTPS domain on Railway.
sidebar:
  order: 2
---

Use one VxPipe container, a PostgreSQL service with a persistent volume and
a private [Railway Bucket](https://docs.railway.com/storage-buckets). Keep
all three in the same project and environment. Live calls belong to one
process, so start with one replica.

## Create the services

1. Add PostgreSQL as `Postgres`. Use private networking for the database.
2. Add a private bucket named `Bucket` for call details and recordings.
3. Add a Docker service named `VxPipe` from `ghcr.io/vxpipe/vxpipe:VERSION`.
   Replace `VERSION` with the published version you want to run.
4. Generate a public HTTPS domain for VxPipe targeting port `4000`.
   Configure the variables and migration command before deploying.

## Set environment variables

Set these variables on VxPipe. The references resolve inside Railway.
`Bucket.BUCKET` supplies the actual storage name, which can differ from the
display name. Leave the bucket name out of the endpoint URL.

| Variable | Value |
| --- | --- |
| `DATABASE_URL` | `${{Postgres.DATABASE_URL}}` |
| `APP_HOST` | `${{RAILWAY_PUBLIC_DOMAIN}}` |
| `PORT` | `4000` |
| `VXPIPE_PROXY_MODE` | `managed` |
| `STORAGE_BUCKET` | `${{Bucket.BUCKET}}` |
| `AWS_REGION` | `${{Bucket.REGION}}` |
| `AWS_ENDPOINT_URL_S3` | `${{Bucket.ENDPOINT}}` |
| `AWS_ACCESS_KEY_ID` | `${{Bucket.ACCESS_KEY_ID}}` |
| `AWS_SECRET_ACCESS_KEY` | `${{Bucket.SECRET_ACCESS_KEY}}` |
| `VXPIPE_S3_URL_STYLE` | `virtual` |

### First deployment secrets

Railway [template generators](https://docs.railway.com/templates/create)
create separate signing, credential encryption and setup secrets at install
time. PostgreSQL has its own generated password. Railway manages the bucket
credentials. For manual installation, generate the following values once.

| Variable | Manual generation |
| --- | --- |
| `SECRET_KEY_BASE` | Run `openssl rand -hex 32`. |
| `VXPIPE_SETUP_TOKEN` | Run `openssl rand -hex 32` again for a different value. |
| `VXPIPE_ENCRYPTION_KEY` | Generate a third independent value with `openssl rand -hex 32`. |

Keep the signing and encryption keys stable. Copy the encryption key into a
password manager separately from your database backup and verify that copy
before sealing the variable. Losing it makes stored credentials unreadable.

## Configure the public URL

Managed mode trusts HTTPS and client IP headers on the configured hostname.
Use only Railway's [HTTP proxy](https://docs.railway.com/networking/public-networking)
for public access. Keep the application port off TCP proxies and keep
untrusted services out of the private network. Any direct client that can
reach the port can forge the headers.

For a custom domain, set `APP_HOST` to that hostname without a scheme, port
or path. Use the same HTTPS origin for the Installation URL.

Set `TELEPHONY_HOST` only when carrier ingress uses a different public origin or
mount prefix. Railway's HTTPS routing supports the application's HTTP listener;
browser WebRTC still needs its own reachable media path.

## Deploy and check

Set the [pre-deploy command](https://docs.railway.com/deployments/pre-deploy-command)
to:

```shell
/app/bin/migrate
```

It uses the application environment to apply the database migrations bundled with
that image. It creates the schema on an empty database and applies pending
migrations on upgrades. A nonzero exit stops deployment. Use the image's default
entrypoint for the application service.

Set the [healthcheck path](https://docs.railway.com/deployments/healthchecks) to
`/healthz`. It returns HTTP 200 when the HTTP handler is running; it does not test
PostgreSQL, provider authorization or call readiness.

Open `/auth/setup` and confirm the HTTPS Installation URL. Copy
`VXPIPE_SETUP_TOKEN` from the VxPipe service variables into **Local setup proof**
to [create the first Superadmin](../roles-and-tenants.md#first-account).
Remove the token and redeploy after setup. The token only applies to an empty installation. It cannot reset an account
or replace the proof required when upgrading a populated database.

Verify that a test call publishes its details to the private bucket. If
recording is enabled, check playback after redeploying the app.
Before accepting callers, check account setup, credential saving, a published flow, bidirectional audio, a tool invocation, transfers and hangup.

## Restart and recovery

Application replacement ends in-memory call resources. Let active calls finish
before a deployment. Keep database backups and encryption keys independently
recoverable; preserve object storage across application replacements.

Use the image version with its matching database schema. Follow the release's
rollback instructions when a database migration cannot be reversed safely. See
[Operations](../operations.md#backup-restart-and-retention).
