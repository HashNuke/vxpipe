import type { Meta, StoryObj } from "@storybook/react-vite";
import { useMemo } from "react";
import { MemoryRouter } from "react-router";
import { IntegrationsApp } from "../../IntegrationsApp";
import { StoryWorkspace } from "../stories/StoryWorkspace";
import { fixtureTenant as tenant, tenantDirectoryFixture } from "./tenantDirectoryFixture";
import type { Theme } from "../authentication/types";

function fixture(initialConnected: boolean, readOnly: boolean, inventoryDelay: number, inherited: boolean) {
  let connected = initialConnected;
  let generation = 1;
  const directory = tenantDirectoryFixture({ inventoryDelay, readOnly, inherited });
  return async (input: RequestInfo | URL, init?: RequestInit) => {
    const path = String(input);
    const body = init?.body ? JSON.parse(String(init.body)) : {};
    const saved = () => ({ id: "fixture-mcp", tenant_key: tenant.key, server_name: "Fixture tools",
      endpoint: "https://mcp.example.test/mcp", auth_method: "none", generation, status: "connected", tool_count: 2, can_edit: !readOnly });
    if (path.endsWith("/mcp-discovery")) return Response.json({ discovery: { ...body, outcome: "anonymous", suggested_method: "none", server_name: "Fixture tools" } });
    if (!path.includes("/mcp-connections")) return directory(input, init, connected ? [saved()] : []);
    if (init?.method === "POST") { connected = true; return Response.json({ connection: saved() }, { status: 201 }); }
    if (init?.method === "PATCH") { if (!body.refresh_tools) generation++; return Response.json({ connection: saved() }); }
    if (init?.method === "DELETE") { connected = false; generation++; return Response.json({ connection: { ...saved(), status: "revoked" } }); }
    if (path.endsWith("/mcp-connections/fixture-mcp")) return Response.json({ connection: { ...saved(), tools: [{ name: "list_events" }, { name: "create_event" }] } });
    return Response.json({}, { status: 404 });
  };
}
function Preview({ theme = "dark", connected = false, readOnly = false, inventoryDelay = 0, inherited = false }: {
  theme?: Theme; connected?: boolean; readOnly?: boolean; inventoryDelay?: number; inherited?: boolean;
}) {
  const fetchImpl = useMemo(() => fixture(connected, readOnly, inventoryDelay, inherited), [connected, readOnly, inventoryDelay, inherited]);
  return <StoryWorkspace path="/t/fixture/services" tenant={tenant} theme={theme}><MemoryRouter initialEntries={["/t/fixture/services"]}>
    <IntegrationsApp scope={{ kind: "tenant", tenantKey: "fixture", tenantName: "Fixture" }} csrfToken="fixture" canEdit={!readOnly} canManageMcps={!readOnly} fetchImpl={fetchImpl} onNavigate={() => undefined} />
  </MemoryRouter></StoryWorkspace>;
}
const meta = { title: "Vxpipe/Console/Integrations/Production tenant inventory", component: Preview,
  args: { theme: "dark" }, argTypes: { theme: { control: "select", options: ["dark", "light"] } },
  parameters: { layout: "fullscreen", docs: { description: { component: "Production tenant inventory and MCP dialogs with in-memory responses; no real network or credentials." } } },
} satisfies Meta<typeof Preview>;
export default meta;
type Story = StoryObj<typeof meta>;
export const Connect: Story = {};
export const SlowNavigation: Story = { args: { connected: true, inventoryDelay: 3000 } };
export const Connected: Story = { args: { connected: true } };
export const ReadOnly: Story = { args: { connected: true, readOnly: true } };

export const InheritedNative: Story = { args: { inherited: true } };
