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

The flow editor has its own stable major.minor.patch in `vxpipe-flow-editor/VERSION`. Bump it whenever the portable files change. Run `python3 -B -m unittest discover skills/test`. The [discovery draft](https://github.com/cloudflare/agent-skills-discovery-rfc) schema version is independent.

The documentation workflow imports the handbook, then runs `bin/publish-skills skills/vxpipe-flow-editor SITE` against a fresh website checkout. It verifies immutable archive bytes before updating the catalogue and index. The workflow compares the built static files with the staged originals. Only a successful build reaches the website branch, in one fast-forward push. A rejected push needs a fresh checkout and rebuild. Keep prior archives in the website tree. Never reuse a released version or edit the generated index by hand.

After deployment, request `/.well-known/agent-skills/index.json` with the previous ETag, download the referenced archive and compare its SHA-256 with the index. Check the original pinned URL and the catalogue at `/docs/skills` too.
