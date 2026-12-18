import type { Meta, StoryObj } from "@storybook/react-vite";
import { useMemo } from "react";
import { MemoryRouter } from "react-router";
import { StoryWorkspace } from "../stories/StoryWorkspace";
import { IntegrationsApp } from "../../IntegrationsApp";
import { modelCatalogFixture } from "../modelCatalogFixtures";
import type { Theme } from "../authentication/types";
import { listedMethod, type McpDirectoryEntry, type McpRecipe } from "./listedMcp";

type Authentication = "api_key" | "bearer" | "basic" | "none";
function fixture(authentication: Authentication, connected: boolean, readOnly: boolean, outage: boolean) {
    const tenant = { key: "fixture", name: "Fixture" };
    let saved = connected;
    let generation = 1;
    const recipe: McpRecipe = authentication === "api_key" ? { type: "api_key", header_name: "X-Calendar-Key" } : { type: authentication };
    const entry: McpDirectoryEntry = { directory_id: "fixture-directory", integration_id: "calendar", revision: 1,
      name: "Calendar tools", endpoint: "https://calendar.example.test/mcp", authentication: recipe,
      setup_notes: "Create credentials in your Calendar account, then enter them below.",
      setup_url: "https://calendar.example.test/settings", documentation_url: "https://calendar.example.test/docs" };
    const reference = { directory_id: entry.directory_id, integration_id: entry.integration_id, entry_revision: entry.revision,
      page: { scope: "tenant", category: "calendar", limit: 20 } };
    const record = () => ({ id: "fixture-listed", tenant_key: "fixture", endpoint: entry.endpoint, server_name: entry.name,
      auth_method: listedMethod(entry), generation, status: "connected", tool_count: 2, can_edit: !readOnly,
      directory_id: `${entry.directory_id}/${entry.integration_id}`, directory_entry: entry });
    return async (input: RequestInfo | URL, init?: RequestInit) => {
      const path = String(input);
      const url = new URL(path, "https://console.example.test");
      if (url.pathname.endsWith("/sip-accounts")) return init?.method === "POST"
        ? Response.json({ error: { code: "sip_server_not_allowed" } }, { status: 422 })
        : Response.json({ accounts: [] });
      if (url.pathname.endsWith("/telnyx-connection") && !init?.method) return Response.json({
        tenant, platform_application_id: null, credential: null, applications: [],
        webhook_urls: { platform: "https://calls.example.test/webhooks/platform/telnyx",
          tenant: "https://calls.example.test/webhooks/tenants/fixture/telnyx" },
      });
      if (url.pathname.includes("/service-bindings/") && !init?.method) return Response.json({ tenant, bindings: [], model_catalog: modelCatalogFixture,
        provider_capabilities: { google: ["credential", "llm"], telnyx: ["credential", "telephony"] } });
      const body = init?.body ? JSON.parse(String(init.body)) : {};
      if (path.endsWith("/mcp-discovery")) return Response.json({ discovery: { ...body, outcome: "anonymous", suggested_method: "none", server_name: "Fixture tools" } });
      if (init?.method && init.method !== "GET" && !url.pathname.includes("/mcp-connections")) return Response.json({}, { status: 422 });
      if (init?.method === "POST" && !body.listing) return Response.json({}, { status: 422 });
      if (init?.method === "POST") { saved = true; return Response.json({ connection: record() }, { status: 201 }); }
      if (init?.method === "PATCH") { if (!body.refresh_tools) generation++; return Response.json({ connection: record() }); }
      if (init?.method === "DELETE") { saved = false; generation++; return Response.json({ connection: { ...record(), status: "revoked" } }); }
      if (path.endsWith("/mcp-connections/fixture-listed")) return Response.json({ connection: { ...record(), tools: [{ name: "list_events" }, { name: "create_event" }] } });
      if (path.endsWith("/categories")) return outage ? new Response(null, { status: 503 }) : Response.json({ categories: [{ id: "calendar", name: "Calendar", integration_count: 1 }] });
      const row = { id: "calendar", revision: 1, name: entry.name, kind: "mcp", summary: "Find and manage calendar events.",
        listing: reference, connection: { endpoint: entry.endpoint, authentication: recipe }, connections: [], mcp_connections: saved ? [record()] : [], can_connect: !saved && !readOnly,
        setup_notes: entry.setup_notes, setup_url: entry.setup_url, documentation_url: entry.documentation_url };
      const category = url.searchParams.get("category");
      const search = url.searchParams.get("q")?.trim().toLowerCase();
      const providers = [
        { category: "ai", provider: "google", name: "Google AI Studio", capabilities: ["llm"] },
        { category: "telephony", provider: "telnyx", name: "Telnyx", capabilities: ["telephony"] },
      ].filter(item => search ? item.name.toLowerCase().includes(search) : item.category === category)
        .map(({ provider, name, capabilities }) => ({ id: "provider-" + provider, kind: "provider", name, capabilities,
          connection: { provider_id: provider }, connections: [], can_connect: !readOnly }));
      const includeCalendar = search ? entry.name.toLowerCase().includes(search) && (!outage || saved)
        : category === "connected" ? saved : category === "calendar" && !outage;
      const items = includeCalendar ? [row, ...providers] : providers;
      const local = category === "connected";
      return Response.json({ tenant, installation_version: "0.1.0", connections: [], mcp_connections: saved ? [record()] : [],
        directory_status: local ? "local" : outage ? "unavailable" : "available",
        fallback_items: !local && outage ? items : [], local_items: local ? items : [],
        page: local || outage ? null : { items, pagination: { total_items: items.length, start_index: items.length ? 1 : 0, end_index: items.length, next_cursor: null, previous_cursor: null } } });
    };
}
function Preview({ theme = "dark", authentication = "api_key", connected = false, readOnly = false, outage = false }: {
  theme?: Theme; authentication?: Authentication; connected?: boolean; readOnly?: boolean; outage?: boolean;
}) {
  const fetchImpl = useMemo(() => fixture(authentication, connected, readOnly, outage), [authentication, connected, readOnly, outage]);
  const path = outage ? "/t/fixture/services" : "/t/fixture/services/calendar";
  return <StoryWorkspace breadcrumbs={false} path={path} tenant={{ key: "fixture", name: "Fixture" }} theme={theme}>
    <MemoryRouter initialEntries={[path]}>
      <IntegrationsApp scope={{ kind: "tenant", tenantKey: "fixture", tenantName: "Fixture" }}
        actorId="fixture-user" csrfToken="fixture" canEdit={!readOnly} canManageMcps={!readOnly}
        fetchImpl={fetchImpl} onNavigate={() => undefined} />
    </MemoryRouter>
  </StoryWorkspace>;
}
const meta = { title: "Vxpipe/Console/Integrations/Production listed MCP", component: Preview,
  args: { theme: "dark" }, argTypes: { theme: { control: "select", options: ["dark", "light"] } },
  parameters: { layout: "fullscreen", docs: { description: { component: "Production listed static MCP forms with in-memory responses. No real HTTP calls or provider credentials." } } },
} satisfies Meta<typeof Preview>;
export default meta;
type Story = StoryObj<typeof meta>;
export const ApiKey: Story = {};
export const Bearer: Story = { args: { authentication: "bearer" } };
export const Basic: Story = { args: { authentication: "basic" } };
export const Anonymous: Story = { args: { authentication: "none" } };
export const SavedDuringOutage: Story = { args: { connected: true, outage: true } };
export const ReadOnly: Story = { args: { connected: true, readOnly: true } };
