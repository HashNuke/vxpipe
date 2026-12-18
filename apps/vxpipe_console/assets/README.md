# Vxpipe Console assets

Phoenix serves the bundled React frontend and mounts the Gateway on the same origin.
Run `npm test` here for Console frontend tests. The tagged browser scenarios bundle
`src/test/SampleCaller.tsx` separately and serve it on a test-only loopback host.
The caller exercises room creation, sample admission and WebRTC negotiation.

## Local provider fixtures

The default browser sample uses its provisioned Google/Deepgram tenant. Local model and Morse
selections are explicit inline flow fields with host-configured adapters; environment
profile switches are removed. See [local fixtures](../../../docs/en/development/local-development.md)
for the deterministic direct-PCM voice test. It verifies local STT and audible Morse output
without provider credentials. Browser microphone RTP is Opus, while Morse STT takes linear16.

From the repository root:

```shell
mix assets.setup
bin/dev
```

`mix assets.setup` installs and builds the root `@vxpipe/core` and `@vxpipe/react`
workspaces before installing the Console assets. This keeps a clean Console build on the
packages' declared distribution entry points.

To check, test, or build the frontend without starting the endpoint:

```shell
mix assets.test
mix assets.build
```

The root Storybook includes production Console views alongside `@vxpipe/react`. It
uses deterministic view models and does not require Phoenix, PostgreSQL, media access, or a live
call. Run it from the repository root:

```shell
npm ci
npm ci --prefix apps/vxpipe_console/assets
npm run build
npm run storybook
```

Open `http://127.0.0.1:6006/`. Individual page stories expose their important states through
Storybook Controls. Under **Vxpipe**, **@vxpipe/react** contains the reusable package's
Workbench, and **Console** contains the application pages and flow editor.
Console stories are grouped by site section. Start at **Console / Tenants / Directory**
or **Console / Dashboard / Overview**. Reusable controls live under **Console / shared**,
and section-specific controls under **components**. **Flow Editor** follows the same
pattern with full editor pages and controls for individual editing tasks.

Use `Vxpipe/React/...` and `Vxpipe/Console/...` for story titles. The Storybook manager
renders the React folder as `@vxpipe/react`, preserving the package name without treating
its slash as another folder. Keep these prefixes consistent: `vxpipe_console` and
`Vxpipe/Console` produce the same Storybook ID with conflicting parent relationships.

The browser uses only the scoped, short-lived connection details returned by the
gateway. There is no build-time gateway URL or frontend environment file, and
credentials must never be added to browser assets.

In HTTP mode, set `APP_HOST` to a hostname or interface address to change the
Phoenix bind address. Without `APP_HOST`, Phoenix binds to `0.0.0.0` on port 4000.

By default, `bin/dev` uses trusted HTTPS within the tailnet. Phoenix supervises
its esbuild watcher and is the only web server, listening with a Tailscale certificate
on HTTPS port 4000. It serves the assets and invokes the mounted gateway on that same
origin. The machine FQDN and Tailscale address are discovered automatically.
Run `bin/dev --http` to omit TLS for local troubleshooting.

The Console shell uses one React navigation component for administrative pages. Diagnostics mounts the same component as an independent island;
LiveView retains ownership of the live panel DOM. Navigation/search data is always
loaded through the authenticated, scoped Console APIs.

Tailwind writes `admin-ui.css`; esbuild owns `admin.css` and its other entry CSS.
Keep these outputs separate: independent development watchers must never overwrite
one another. Administrative documents load the Tailwind sheet after bundled styles.
