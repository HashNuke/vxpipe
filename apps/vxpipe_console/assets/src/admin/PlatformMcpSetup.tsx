import { Tabs, TabsContent, TabsList, TabsTrigger } from "./components/ui/tabs";
import { CopyButton } from "./CopyButton";

export function PlatformMcpSetup({ endpoint }: { endpoint: string }) {
  const argument = /^[a-zA-Z0-9._:/-]+$/.test(endpoint)
    ? endpoint
    : "'" + endpoint.replaceAll("'", "'\\''") + "'";
  const clients = [
    { name: "General", value: endpoint, hint: "Add this URL as a remote MCP server in your agent’s settings." },
    { name: "Codex", value: `codex mcp add vxpipe --url ${argument}\ncodex mcp login vxpipe` },
    { name: "Claude Code", value: `claude mcp add --transport http vxpipe ${argument}`, hint: "Then open Claude Code and run /mcp to sign in." },
    { name: "OpenCode CLI", value: `opencode mcp add vxpipe --url ${argument}\nopencode mcp auth vxpipe` },
  ];
  return (
    <section aria-label="Platform MCP setup" className="p-4 sm:p-6">
      <div className="max-w-[74ch] space-y-4 text-sm leading-6">
        <p>With your permission, your coding agent can inspect connected services, manage users, build and publish voice flows, and place calls.</p>
        <Tabs defaultValue="General">
          <TabsList aria-label="Coding agent" className="grid w-full grid-cols-2 group-data-[orientation=horizontal]/tabs:h-auto sm:flex sm:w-fit">
            {clients.map(({ name }) => <TabsTrigger key={name} value={name}>{name}</TabsTrigger>)}
          </TabsList>
          {clients.map(({ name, value, hint }) => (
            <TabsContent key={name} value={name}>
              <CopyExample label={name === "General" ? "Copy MCP URL" : `Copy ${name} commands`} value={value} />
              {hint && <p>{hint}</p>}
              <p>Review the tenants and OAuth permissions. Deny the connection if the agent would get more access than it needs.</p>
            </TabsContent>
          ))}
        </Tabs>
        <div className="border-t border-[var(--admin-line)] pt-3">
          <a href="https://vxpipe.com/docs/skills" target="_blank" rel="noreferrer" className="font-semibold underline underline-offset-4">
            Get the vxpipe-flow-editor skill
          </a>
          <p>Installing the skill grants no access. It helps your agent configure greetings, tools and transfers. Try asking for a draft first.</p>
          <CopyExample label="Copy example prompt" value="Draft a library receptionist flow. Show me the changes before saving." />
        </div>
      </div>
    </section>
  );
}

function CopyExample({ label, value }: { label: string; value: string }) {
  return <div className="my-2 flex flex-wrap items-start gap-2 rounded-sm border border-[var(--admin-line)] bg-[var(--admin-bg)] p-3">
    <code className="min-w-0 flex-1 basis-44 whitespace-pre-wrap text-xs leading-5 [overflow-wrap:anywhere]">{value}</code>
    <CopyButton value={value} aria-label={label} compact />
  </div>;
}
