---
title: Install with Docker
description: Run VxPipe on your server using Docker and PostgreSQL.
sidebar:
  order: 3
---

Run VxPipe behind a public HTTPS reverse proxy. Use PostgreSQL for persistent
application data and S3-compatible storage for call-detail files.

## Prepare the host

You need Docker, a PostgreSQL database reachable from the container, and a public
hostname. Configure your reverse proxy to forward HTTP and WebSocket traffic to
the application's internal port.

Use the image `ghcr.io/vxpipe/vxpipe`. Replace `VERSION` in the commands below with
the version number without the leading `v` (for example, `0.8.0`). The `latest`
tag follows the latest stable GitHub Release after its image passes verification.
Pin a version or digest for repeatable deployments.

## Configure the application

Create a protected `vxpipe.env` file:

```dotenv
DATABASE_URL=postgresql://USER:PASSWORD@DB_HOST:5432/vxpipe
APP_HOST=voice.example.com
PORT=4000
SECRET_KEY_BASE=REPLACE_WITH_SIGNING_SECRET
VXPIPE_CREDENTIAL_KEY_ID=primary
VXPIPE_CREDENTIAL_KEYS={"primary":"REPLACE_WITH_BASE64_KEY"}
```

Replace each placeholder. `APP_HOST` is a hostname without a scheme or path.
Generate the signing secret and encryption key separately:

```shell
openssl rand -hex 32
openssl rand -base64 32
```

Use the first output for `SECRET_KEY_BASE` and the second inside the keyring JSON.
Keep these values across deployments and back up the keyring separately from
PostgreSQL. See [deployment settings](../operations.md#deployment-settings) for object storage and other
optional settings. Add provider credentials through Console after startup.

## Migrate the database

Create the PostgreSQL database named in `DATABASE_URL`, then run this command
from the Docker host before starting or upgrading VxPipe:

```shell
docker pull ghcr.io/vxpipe/vxpipe:VERSION
docker run --rm \
  --read-only --tmpfs /tmp:rw,noexec,nosuid,nodev \
  --cap-drop ALL --security-opt no-new-privileges \
  --env-file ./vxpipe.env \
  --entrypoint /app/bin/migrate \
  ghcr.io/vxpipe/vxpipe:VERSION
```

The examples run VxPipe as the image’s non-root user with a read-only root
filesystem. The release writes temporary configuration under `/tmp`. Keep that
directory writable when applying your own container settings.

Docker runs `/app/bin/migrate` inside a temporary container and removes the
container when it exits. The PostgreSQL data remains. Nothing needs installing
on the host beyond Docker. If PostgreSQL is in another container, add the same
`--network` option used by the application so both can reach it.

The image contains the versioned migrations from `vxpipe_persistence`. On a new
database they create the tables and indexes; on later runs Ecto applies only
versions missing from `schema_migrations`. Use the same image version and database
settings for migration and application startup. Start the app only if the command
succeeds; a migration error produces a nonzero exit status.

For an already-running container named `vxpipe`, the equivalent command using
that container's installed version and environment is:

```shell
docker exec vxpipe /app/bin/migrate
```

## Start the container

By default, VxPipe trusts the proxy’s HTTPS forwarding header only from loopback. Run the
reverse proxy in the application container’s network namespace so it can reach
`127.0.0.1:4000`. A separate bridge network or a host proxy forwarding to a
published application port can leave `/healthz` working while Console returns 404.

For a remote HTTPS proxy, see [managed proxy mode](railway.md#configure-the-public-url).
Only enable it when the proxy overwrites both `X-Forwarded-Proto` and
`X-Real-IP` and untrusted clients cannot reach the container directly.

For a loopback proxy, point the public hostname at this host and use Caddy for HTTPS.
Replace `voice.example.com` with the same hostname you set in `APP_HOST`.
Restrict access to the intended operator during first-account setup. For an
internet-facing deployment, generate a separate `openssl rand -hex 32` value
for `VXPIPE_SETUP_TOKEN` before first startup. Enter it in **Local setup proof**.

```shell
docker run --detach \
  --name vxpipe \
  --restart unless-stopped \
  --read-only --tmpfs /tmp:rw,noexec,nosuid,nodev \
  --cap-drop ALL --security-opt no-new-privileges \
  --env-file ./vxpipe.env \
  --publish 80:80 --publish 443:443 \
  ghcr.io/vxpipe/vxpipe:VERSION

docker run --detach \
  --name vxpipe-proxy \
  --restart unless-stopped \
  --network container:vxpipe \
  --volume vxpipe-caddy-data:/data \
  caddy:2-alpine caddy reverse-proxy \
  --from https://voice.example.com --to http://127.0.0.1:4000
```

Check `https://voice.example.com/healthz`, then open
`https://voice.example.com/auth/setup` and
[create your first account](../roles-and-tenants.md#first-account).
Verify a real call to check providers and media.

Telephony requires reachable HTTPS/WSS callbacks. Browser calls also require a
working WebRTC media path; proxying the HTTP listener alone does not provide it.

## Upgrades and data

Back up the database, pull the selected image version, run its migrations and
recreate the application and proxy containers together. Remove the proxy first
and retain its certificate volume. Preserve PostgreSQL, object storage and
encryption keys. Follow the release's schema compatibility instructions when
rolling back.

Live calls belong to the running application process. Let active calls finish
before replacing it. See [Operations](../operations.md#backup-restart-and-retention) for backup and recovery.
