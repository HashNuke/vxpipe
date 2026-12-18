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
