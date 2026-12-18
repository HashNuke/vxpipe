import type { Meta, StoryObj } from "@storybook/react-vite";
import { useMemo } from "react";
import { MemoryRouter } from "react-router";
import { StoryWorkspace } from "../stories/StoryWorkspace";
import { IntegrationsApp } from "../../IntegrationsApp";
import { fixtureTenant, tenantDirectoryFixture } from "../stories/tenantDirectoryFixture";
import type { Theme } from "../authentication/types";

const saved = { id: "saved-tools", tenant_key: "fixture", endpoint: "https://mcp.example.test/mcp", server_name: "Team tools", auth_method: "none", generation: 1, status: "connected", tool_count: 0, can_edit: true };

function recoveryFixture(brokenLogo: boolean, outage: boolean) {
  const directory = tenantDirectoryFixture({ platform: !brokenLogo && !outage, outage });
  let connected = outage;
  return async (input: RequestInfo | URL, init?: RequestInit) => {
    const url = new URL(String(input), "https://console.example.test");
    if (url.searchParams.has("cursor")) return Response.json({ error: { code: "cursor_mismatch" } }, { status: 400 });
    if (url.pathname.endsWith("/categories")) return outage ? new Response(null, { status: 503 }) : Response.json({
      categories: brokenLogo ? [{ id: "calendar", name: "Calendar", integration_count: 1 }] : [],
    });
    if (outage && url.pathname.endsWith("/mcp-connections/saved-tools")) {
      if (init?.method === "DELETE") connected = false;
      return Response.json({ connection: { ...saved, status: connected ? "connected" : "revoked", generation: connected ? 1 : 2, tools: [] } });
    }
    const response = await directory(input, init, connected ? [saved] : []);
    if (!brokenLogo || !url.pathname.endsWith("/integrations")) return response;
    const inventory = await response.json();
    if (url.searchParams.get("category") === "calendar") {
      inventory.page.items = [{ id: "tools", kind: "mcp", name: "Tools server", connection: { endpoint: "https://mcp.example.test/mcp" },
        connections: [], mcp_connections: [], can_connect: false, logo_url: "https://127.0.0.1:1/missing-logo.png" }];
      Object.assign(inventory.page.pagination, { total_items: 1, start_index: 1, end_index: 1 });
    }
    return Response.json(inventory);
  };
}

function Preview({ theme = "dark", brokenLogo = false, outage = false }: { theme?: Theme; brokenLogo?: boolean; outage?: boolean }) {
  const tenant = brokenLogo || outage ? fixtureTenant : undefined;
  const path = tenant ? "/t/fixture/services" : "/platform/services";
  const initial = tenant ? path + "/calendar" : path + "?q=google&cursor=old-page";
  const fetchImpl = useMemo(() => recoveryFixture(brokenLogo, outage), [brokenLogo, outage]);
  return <StoryWorkspace path={path} tenant={tenant} theme={theme}>
    <MemoryRouter initialEntries={[initial]}>
      <IntegrationsApp scope={tenant ? { kind: "tenant", tenantKey: tenant.key, tenantName: tenant.name } : { kind: "platform" }}
        fetchImpl={fetchImpl} csrfToken="fixture" canManageMcps canEdit onNavigate={() => undefined} />
    </MemoryRouter>
  </StoryWorkspace>;
}

const meta = { title: "Vxpipe/Console/Integrations/Directory recovery", component: Preview,
  args: { theme: "dark" }, argTypes: { theme: { control: "select", options: ["dark", "light"] } },
  parameters: { layout: "fullscreen", docs: { description: { component: "Production cursor recovery with local fixture responses; no directory HTTP requests." } } },
} satisfies Meta<typeof Preview>;
export default meta;
type Story = StoryObj<typeof meta>;
export const InvalidPage: Story = {};

// Browsers block this local unsafe port before network I/O.
export const BrokenLogo: Story = { args: { brokenLogo: true } };

export const DirectoryUnavailable: Story = { args: { outage: true } };
