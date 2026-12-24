# Vxpipe coding agent skills

Each directory is a portable skill. Install [vxpipe-flow-editor](vxpipe-flow-editor/SKILL.md) to create and edit voice flows with Platform MCP.

For Codex, run this from the repository root for a first install.

```sh
mkdir -p "$HOME/.agents/skills"
cp -R skills/vxpipe-flow-editor "$HOME/.agents/skills/"
codex mcp add vxpipe --url https://YOUR_HOST/mcp
codex mcp login vxpipe
```

Replace YOUR_HOST with the Vxpipe installation. Skip registration if the connection exists. Review the tenant and permissions on the consent screen. Start a fresh session and invoke `$vxpipe-flow-editor`. Other agents can install the complete directory in their supported skills location. Python 3 is optional for the local prompt binding helper.

Read [Platform MCP](../docs/en/usage/platform-mcp.md) for permissions and available lookups. The [Library QA diagnostic](../library-server-sample/SKILL.md) stays with its sample because it requires a specific test host.

## Release a skill

The flow editor has its own stable major.minor.patch in `vxpipe-flow-editor/VERSION`. Bump it whenever the portable files change. Run `python3 -B -m unittest discover skills/test` locally. The [discovery draft](https://github.com/cloudflare/agent-skills-discovery-rfc) schema version is independent.

On the documentation branch (normally main), the documentation workflow runs `bin/publish-skills skills/vxpipe-flow-editor`. This is a publishing command that uses GitHub CLI and GITHUB_SHA. It creates a public release such as `skills-vxpipe-flow-editor-v1.0.0` on vxpipe/vxpipe with a single packaged asset and keeps the application release marked latest. It reuses existing releases only after checking the exact downloaded bytes. Never edit a released asset or reuse a tag. Repository-wide immutability is optional and the publisher never enables it.

The website checkout independently downloads the public asset without credentials, verifies SHA-256, then generates the index and catalogue from the same metadata. Only a successful build reaches the website branch in one fast-forward push. If a download or build fails, fix the problem and rerun the documentation workflow. An unchanged verified release can be reused. For a conflicting or damaged release, investigate and cut a new version. Do not delete older downloads.

After deployment, request `/.well-known/agent-skills/index.json` with the previous ETag, follow the GitHub download redirects and compare the SHA-256 with the index. Check the original pinned URL and the catalogue at `/docs/skills` too.
