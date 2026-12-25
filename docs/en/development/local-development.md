---
title: Development workflow
description: Prepare a checkout, run the Console and contribute to the canonical handbook.
sidebar:
  order: 1
---

## Prepare a checkout

Use the versions in [`.tool-versions`](../../../.tool-versions): Erlang/OTP 29,
Elixir 1.20, Node.js and Python. Also install PostgreSQL, Rust, C/C++ build tools,
`pkg-config` and OpenSSL development headers. Start PostgreSQL before setup.

```shell
git clone https://github.com/vxpipe/vxpipe.git
cd vxpipe
bin/setup
bin/dev
```

Run setup in each checkout/worktree. It fetches the locked dependencies, builds assets,
creates local secrets and migrates isolated development and test databases.
Fresh checkouts generate one `VXPIPE_ENCRYPTION_KEY` in `.env`. Keep it with
your local secrets. Rerunning setup preserves the entire file. When replacing
an older checkout that uses `VXPIPE_CREDENTIAL_KEYS`, use a fresh worktree and
its isolated database. Keep the old database and its original keys together
if you need that data. Changing the key cannot convert an existing database.
Use `bin/dev` to load the file or export the settings before starting Mix.
If `.env` goes missing after setup, restore it from backup before rerunning.
Use `bin/setup --with-lynx` when working on the formal verification lane.

Setup prints Console and Storybook URLs. `bin/dev` loads the checkout's `.env` and
starts the umbrella with frontend rebuilds. Restart after backend/runtime config
changes. Direct Mix commands use worktree database defaults but do not load `.env`.

Checkouts that previously applied the Google replay patch need a one-time dependency refresh before their next setup or QA deployment. From the umbrella root, run `mix deps.clean req_llm` followed by `bin/setup`. This replaces the old ReqLLM sources and compiled artifacts with the release pinned in `mix.lock`.

## Isolation and HTTPS

Ignored `.vxpipe/worktree.json` records checkout identity, databases and ports.
Switching branches within a checkout retains that identity. Database ownership
checks prevent one worktree from taking over another's data. Explicit database,
`PORT` and `STORYBOOK_PORT` overrides take precedence over assigned defaults.

To assign new ports, stop the checkout's servers and run:

```shell
bin/setup --reassign-ports
```

For HTTPS on a configured Tailscale machine with `jq` installed:

```shell
bin/dev --tailscale
```

This uses the machine's Tailscale address and certificates. Public carrier
callbacks require the separate ingress arrangement described under
[Testing and verification](testing.md#live-telephony).

## Build the Docker image

From the repository root on Linux AMD64, use Docker BuildKit with support for
`COPY --parents`. The build installs its own dependencies, compiles the browser
packages and native codecs, then assembles the Phoenix umbrella release.

```shell
bin/build-image
```

The default local tag is `vxpipe:<VERSION>` from the root version file.
Use `bin/build-image --verify` to build, scan and smoke-test in one command.
To choose another local tag, run `bin/build-image --verify vxpipe:trial`.
The script never pushes an image.

The root `.dockerignore` lists the source files the build needs. Keep host
builds, credentials and database files out of the context. The runtime image
uses the release built inside Docker. Supply the [Docker settings](../usage/install/docker.md)
at runtime and substitute the local tag for the registry image when testing.

The runtime uses the Debian 13 Distroless C++ image with a POSIX shell and
the utilities required by the release scripts. It runs as UID and GID 65532.
It has no package manager. The smoke test runs with a read-only root filesystem,
a writable temporary directory, all Linux capabilities dropped and privilege
escalation disabled.

Run these checks with Bash, Python 3, Docker, curl and OpenSSL installed.

```shell
test/shell/build-image
test/shell/docker-context
test/shell/docker-scan
bin/scan-docker-release
test/shell/docker-release
```

The first three checks exercise the build script, context filter and scan policy. The scan
command runs a pinned Trivy container against a local image export and the
production dependencies in the Hex, Cargo and two npm lockfiles. It downloads
the advisory database and needs temporary disk space for the export. To check a
different local image, pass its tag as the first argument. Run this from the
same source revision used for the build.

Detected secrets, critical vulnerabilities, high-severity vulnerabilities with
an available fix, and scanner failures block the workflow. Review warnings for
unfixed high-severity findings before release. Lockfile scans do not establish
whether affected code is reachable in the application.

For a security rebuild, update the affected image digest in the Dockerfile
and its version tag if needed. Refresh the Debian tools stage as well when a
fix affects its shell, utilities or libraries. Rebuilding with unchanged pins
keeps the same base images, even with `--no-cache`. Rebuild, scan and smoke-test
the new image before releasing it.

The release smoke test uses a disposable PostgreSQL 18 container and fresh
keys, checks packaged resources,
tests offline speech inference, runs migrations twice and checks `/healthz`.
It also fetches the Console setup page and JavaScript over HTTPS through a
temporary Caddy proxy using its own local certificate. It simulates Railway
template variables, checks managed HTTPS and first-account proof enforcement,
then decrypts a test credential in a replacement container. Hosted bucket
access, external providers and media connectivity need separate checks.

### Publish the Docker image

Pull requests to `main` build, scan and smoke-test the image without publishing it.
Before creating a stable GitHub Release, merge the release commit into `main`,
date its changelog and match the Git tag `vX.Y.Z` to the root `VERSION` and both SDK versions.
You can check the release commit locally with a current `origin/main`.

```shell
bin/check-docker-release "v$(cat VERSION)"
```

After the release changes have landed on `main`, `bin/release` creates the
local tag from the committed `VERSION`. It does not push or publish anything.

Publishing the GitHub Release triggers the Docker image workflow. It checks
the tag and commit, builds for Linux AMD64, scans and smoke-tests the resulting
image, then pushes it to `ghcr.io/vxpipe/vxpipe:X.Y.Z`. Mark the new stable
release as latest on GitHub. Once the versioned push succeeds, the workflow
tags the same image as `ghcr.io/vxpipe/vxpipe:latest` if GitHub still lists it
as the latest release. This prevents a retry of an older release from moving
the tag backwards. Find the digest in the workflow summary.
A branch push, a tag alone or a prerelease does not publish an image. Verify
anonymous pulls before announcing the image.

## Run a production release

After preparing the checkout, build the assets and named umbrella release:

```shell
MIX_ENV=prod mix assets.deploy
MIX_ENV=prod mix release vxpipe
```

`assets.deploy` also generates Phoenix's asset manifest and fingerprinted files.
Build it before assembling the release so OAuth pages load the matching assets
after deployment, even when a browser has cached an earlier bundle.

Supply the [runtime configuration](../usage/operations.md#deployment-settings) through your service
manager or container environment. The release does not load `.env` automatically.
Create the PostgreSQL database first, then apply its migrations before starting:

```shell
_build/prod/rel/vxpipe/bin/migrate
_build/prod/rel/vxpipe/bin/vxpipe start
```

`bin/migrate` uses the Phoenix-generated release helper in `vxpipe_persistence`.
It applies the migrations bundled from
[`priv/repo/migrations`](../../../apps/vxpipe_persistence/priv/repo/migrations),
without starting the Console or background jobs. Completed versions are recorded
in PostgreSQL's `schema_migrations` table; subsequent runs apply pending versions.
A migration failure returns a nonzero exit status.

These commands run the packaged release without Mix. Put an HTTPS reverse proxy
in front of its internal `PORT`, set `APP_HOST` to the public hostname without a
scheme, and configure the proxy to redirect HTTP to HTTPS. Development asset
watchers and Storybook are not part of this release.

## Local fixtures

The local Morse provider exercises audio without external credentials:

```shell
cd apps/vxpipe_call_engine
mix test test/vxpipe/call_engine/provider/morse_code/room_round_trip_test.exs
```

The browser sample uses its configured providers; it does not silently switch to
fixtures. Use the provider-backed playground below for a voice call.

Silero VAD uses Ortex. On macOS the project disables Cargo release stripping for
that dependency to avoid malformed native-library string tables. If a checkout
has an older broken artifact, rebuild Ortex in development/test and run the real
inference checks:

```shell
mix deps.compile ortex --force
MIX_ENV=test mix deps.compile ortex --force
mix test apps/vxpipe_call_engine/test/vxpipe/call_engine/speech/silero_test.exs
```

## Provider-backed playground

Configure provider integrations through Console, then create or import a flow
from `examples/flows/`. Select the saved credential names in that flow and
publish it for the intended tenant. Provider/model choices and credentials are
stored in the database; development and production need no application-level
speech-provider enablement.

The retired `VXPIPE_DEV_TENANT` shortcut no longer installs a hard-coded development
call. Use the saved flow's test/playground flow. Verify a spoken exchange and
its transcript: text alone does not prove microphone input or audible playback.
Stop the call when finished.

For a credential-free development check, use the local Morse fixture lane in
[Local fixtures](#local-fixtures).

## Repository map

`apps/` contains the Elixir applications; `packages/` contains reusable browser
clients; `integrations/` is the public integration directory source. Supporting
checkouts sit alongside this one: `../vxpipe-integrations-web` publishes that
directory, and `../vxpipe-docs` is the website checkout of `HashNuke/vxpipe-web`.

Keep code, focused checks and documentation together in coherent commits. Read
[`AGENTS.md`](../../../AGENTS.md) for repository rules. Implementation milestones live in
`~/notes/vxpipe/milestones/` and dated evidence in `~/notes/vxpipe/labnotes/`. See
[Testing and verification](testing.md) for required checks.

## Write documentation

This repository owns the handbook. Use `docs/en/usage` for operator workflows and
`docs/en/development` for architecture and implementation contracts. Architecture
does not need a separate top-level tree. Keep decisions and their reasons with
the chapter that owns the behavior; keep historical test counts in labnotes.

Each page starts with Starlight frontmatter:

```yaml
---
title: A clear page title
description: One sentence explaining what the reader will learn.
sidebar:
  order: 1
---
```

Use relative Markdown links with `.md` extensions and stable headings. Link source
files relative to the document; the website importer converts those to GitHub
links. Put downloadable shared files in `docs/assets/`. Mermaid fences are for
small ownership/flow diagrams; include a prose explanation as well.

English uses `en`, matching
[Starlight's locale convention](https://starlight.astro.build/guides/i18n/).
A regional `en-US` adds no benefit for this handbook. Add future languages to
`docs/locales.json` and mirror the English page paths under their locale directory.
Keep code identifiers and URLs unchanged when translating.

The website imports canonical content into `src/content/docs/<lang>/docs/`.
Do not edit those generated copies. Publication is selected by the application
repository's `DOCS_PUBLISH_BRANCH` variable: `docs` during this work, then `main`
after merge.

From the sibling website checkout, preview canonical edits with:

```shell
npm ci
npm run docs:import -- ../vxpipe/docs
npm run build
npm run preview
```

The importer preserves the landing page, converts handbook links to site routes,
copies shared assets and pins source-code links to the source Git revision. Commit
the canonical changes before publishing so those source links resolve. The
generated `src/content/docs-source.json` records that revision.

## Publish and recover documentation

The `Publish documentation` GitHub workflow imports and builds a documentation
push from the selected branch, then commits the generated files to
`HashNuke/vxpipe-web` on `main`. Its existing Cloudflare Workers Builds integration
deploys that website commit. The workflow uses a write-enabled deploy key scoped
to the website repository, stored as `DOCS_WEBSITE_DEPLOY_KEY` in the canonical
repository's Actions secrets. Rotate the matching website deploy key and source
secret together.

After merging this documentation work, switch the publishing source:

```shell
gh variable set DOCS_PUBLISH_BRANCH --repo vxpipe/vxpipe --body main
```

This setting does not merge branches. Push a documentation change on `main` to
publish from it; once the workflow is on the default branch, it can also be run
manually through GitHub Actions.

For a failed publication, inspect the `Publish documentation` run in the source
repository. An import/build failure leaves the website branch unchanged. Fix
broken links, frontmatter or build errors in their owning repository, then push
the correction or rerun the failed run with `gh run rerun RUN_ID --failed --repo
vxpipe/vxpipe`. A concurrent website push can reject the publisher's push; rerun
to import onto the latest website revision. Never force-push generated content.

After publication succeeds, check the website commit's Cloudflare build separately.
A successful import is not proof of a successful hosted deployment. Confirm the
changed page on the public site and compare the recorded source revision.
