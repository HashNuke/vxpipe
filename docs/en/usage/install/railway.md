---
title: Install on Railway
description: Deploy VxPipe with PostgreSQL and a public HTTPS domain on Railway.
sidebar:
  order: 2
---

<section id="first-time-setup">

**First-time setup**

Sign in to Railway, then follow these steps.

1. Open the template with the button below.
2. Choose a bucket region and click **Deploy**. VxPipe and Postgres default to the preferred deployment region in your Railway workspace settings.
3. For each service, open **Settings → Deploy → Replica Limits**. Set these recommended minimums and deploy the changes.

   | Service | Memory | CPU |
   | --- | --- | --- |
   | VxPipe | 1 GB | 1 vCPU |
   | Postgres | 512 MB | 0.5 vCPU |

   [Benchmarks](../benchmarks/index.md)

4. Open **VxPipe → Variables**. Copy `VXPIPE_SETUP_TOKEN` for step 6.
5. Back up `VXPIPE_ENCRYPTION_KEY` and `SECRET_KEY_BASE` securely. Choose **⋯ → Seal** for each key.
6. Open VxPipe’s Railway domain. Paste the token into **Setup token** to create your first account.
7. Remove only `VXPIPE_SETUP_TOKEN` and redeploy. **VxPipe is ready!**

[![Deploy on Railway](https://railway.com/button.svg)](https://railway.com/deploy/vxpipe)

</section>

## Upgrade VxPipe

1. In Railway, open **VxPipe → Settings → Source**.
2. Change only the version after `ghcr.io/vxpipe/vxpipe:` to the [new release version](https://github.com/vxpipe/vxpipe/releases/latest).
3. Let active calls finish, then review and deploy the change.

## Optional resource limits

Start with one VxPipe replica. Check each service’s **Metrics** tab during
typical call traffic. Raise the limits if usage regularly approaches the cap.

See [Railway’s replica limits](https://docs.railway.com/pricing/cost-control#replica-limits)
and [service metrics](https://docs.railway.com/observability/metrics).

## Choose a region

The template does not pin a service region. VxPipe and Postgres use your preferred Railway
[deployment region](https://docs.railway.com/deployments/regions). Check each
service’s **Settings** to confirm its region. The bucket picker selects storage
separately. Choose the closest available location to your services.
`AWS_REGION` comes from the bucket and does not move your services.

## Create the services

1. Add PostgreSQL as `Postgres`. Use private networking for the database.
2. Add a private bucket named `Bucket` for call details and recordings.
3. Add a Docker service named `VxPipe` from `ghcr.io/vxpipe/vxpipe:VERSION`.
   Replace `VERSION` with the published version you want to run.
4. Generate a public HTTPS domain for VxPipe targeting port `4000`.
   Configure the variables and migration command before deploying.

## Set environment variables

The template supplies the following VxPipe service variables. For manual
setup, enter these values in Railway. References resolve inside Railway.
The [production sample](../../../../env.sample) shows the standalone defaults.
Railway uses `managed` for the HTTPS proxy and `virtual` for bucket addressing.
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
credentials. The setup token becomes available **after deployment** under
**VxPipe → Variables**. For manual installation, generate the following values once.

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

### Create the first Superadmin

1. In Railway, open **VxPipe → Variables** and copy `VXPIPE_SETUP_TOKEN`.
2. Open `/auth/setup` on your public domain. On **Configure URL**, confirm the
   HTTPS Installation URL and select **Continue**.
3. On **Setup SuperAdmin Account**, enter your email and password. Paste the
   token into **Setup token** below **Confirm password** and select
   **Create Superadmin account**. In version 0.8.0 the field is labeled
   **Local setup proof**.
4. Remove only `VXPIPE_SETUP_TOKEN` from Railway, redeploy and sign in again.
   Preserve `SECRET_KEY_BASE` and `VXPIPE_ENCRYPTION_KEY`.

The token only applies to an empty installation. It cannot reset an account
or replace the [proof for a populated database](../roles-and-tenants.md#first-account).

Verify that a test call publishes its details to the private bucket. If
recording is enabled, check playback after redeploying the app.
Before accepting callers, check account setup, credential saving, a published flow, bidirectional audio, a tool invocation, transfers and hangup.

## Restart and recovery

Application replacement ends in-memory call resources. Let active calls finish
before a deployment. Back up PostgreSQL and the private bucket separately.
Keep a protected copy of the installation encryption key outside the database.

### Verify a restore or clone

1. Restore the database and bucket contents into an isolated environment.
   Before starting VxPipe against restored data, confirm the clone has the
   original `VXPIPE_ENCRYPTION_KEY`. A newly generated key cannot decrypt
   credentials from the old database.
2. Run `/app/bin/keys verify` in the restored VxPipe service. If verification
   fails, stop and check that the database and key match. Do not reset the
   keyring or share secrets in a support request.
3. Check a saved credential and open a restored call detail or recording.
   Verify the backup before sealing the key in Railway. You may be unable
   to reveal a sealed variable later.

Use the image version with its matching database schema. Follow the release's
rollback instructions when a database migration cannot be reversed safely. See
[Operations](../operations.md#backup-restart-and-retention).
