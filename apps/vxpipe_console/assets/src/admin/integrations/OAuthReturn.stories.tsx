import type { Meta, StoryObj } from "@storybook/react-vite";
import { useEffect, useMemo, useState } from "react";
import { MemoryRouter } from "react-router";
import { StoryWorkspace } from "../stories/StoryWorkspace";
import { IntegrationsApp } from "../../IntegrationsApp";
import { fixtureTenant, tenantDirectoryFixture } from "../stories/tenantDirectoryFixture";
import type { Theme } from "../authentication/types";
import { saveOAuthDraft } from "./oauthDraft";

function returnFixture(confirmed: boolean, retained: boolean, recoveryOutage: boolean) {
  let active = confirmed;
  let destination = "/t/fixture/services";
  const directory = tenantDirectoryFixture();
  const record = { id: "fixture-connection", tenant_key: "fixture", endpoint: "https://mcp.example.test/mcp", server_name: "Calendar tools",
    auth_method: "oauth", generation: retained ? 3 : 1, status: "connected", tool_count: 0, can_edit: true };
  let recoveryReads = 0;
  const fetchImpl = async (input: RequestInfo | URL, init?: RequestInit) => {
    if (String(input).endsWith("/categories")) return Response.json({ categories: [] });
    if (String(input).includes("cursor=")) return Response.json({ error: { code: "cursor_expired" } }, { status: 410 });
    if (String(input).endsWith("/mcp-discovery")) return Response.json({ discovery: { ...JSON.parse(String(init?.body)), outcome: "oauth", suggested_method: "dcr",
      supported_grants: ["authorization_code"], issuers: ["https://auth.example.test"],
      oauth_client: { callback_url: "https://console.example.test/oauth/mcp/callback", client_id: "https://console.example.test/oauth/client-metadata.json" },
      oauth: { issuer: "https://auth.example.test", registration_endpoint: "https://auth.example.test/register", token_endpoint_auth_methods_supported: ["none"] } } });
    if (String(input).endsWith("/mcp-oauth") || String(input).endsWith("/oauth")) {
      destination = JSON.parse(String(init?.body)).return_to;
      return Response.json({ authorization_url: "https://auth.example.test/authorize?state=fixture", attempt_id: "fixture-retry", connection_id: "fixture-connection" });
    }
    if (String(input).includes("retained_generation=2")) {
      if (recoveryOutage && recoveryReads++ === 0) return new Response(null, { status: 503 });
      return Response.json({ connection: { id: "fixture-connection", tenant_key: "fixture", endpoint: "https://mcp.example.test/mcp", server_name: "Calendar tools",
        auth_method: "oauth", generation: 2, status: "revoked", tool_count: 0, can_edit: true } });
    }
    if (String(input).endsWith("/mcp-connections/fixture-connection")) {
      if (init?.method === "DELETE") active = false;
      return Response.json({ connection: { ...record, tools: [], status: active ? "connected" : "revoked",
        generation: active ? record.generation : record.generation + 1,
        oauth: { registration_method: "dcr", grant_type: "authorization_code", auth_method: "none" } } });
    }
    return directory(input, init, active ? [record] : []);
  };
  return { fetchImpl, destination: () => destination };
}

function Preview({ theme = "dark", connected = false, expiredCursor = false, retained = false, recoveryOutage = false }: { theme?: Theme; connected?: boolean; expiredCursor?: boolean; retained?: boolean; recoveryOutage?: boolean }) {
  const returnTo = `/t/fixture/services/search?q=calendar${expiredCursor ? "&cursor=expired" : ""}`;
  const [handoff, setHandoff] = useState<{ destination: string; count: number }>();
  const [ready, setReady] = useState(false);
  useEffect(() => {
    saveOAuthDraft({ actorId: "fixture-actor", tenantKey: "fixture", attemptId: "fixture-attempt", connectionId: "fixture-connection", returnTo,
      draft: { endpoint: "https://mcp.example.test/mcp", method: "dcr", ...(retained ? { generation: 2 } : {}) } });
    setReady(true);
  }, [returnTo, retained]);
  const fixture = useMemo(() => returnFixture(connected || !!handoff, retained, recoveryOutage), [connected, handoff, retained, recoveryOutage]);
  const callback = handoff ? handoff.destination + (handoff.destination.includes("?") ? "&" : "?") + "mcp=connected&mcp_attempt=fixture-retry"
    : `${returnTo}&mcp=${connected ? "connected" : "denied"}&mcp_attempt=fixture-attempt`;
  return <StoryWorkspace path="/t/fixture/services" tenant={fixtureTenant} theme={theme}>
    {ready && <MemoryRouter key={callback + (handoff?.count ?? 0)} initialEntries={[callback]}>
      <IntegrationsApp scope={{ kind: "tenant", tenantKey: "fixture", tenantName: "Fixture" }} actorId="fixture-actor"
        csrfToken="fixture" canEdit canManageMcps fetchImpl={fixture.fetchImpl} onNavigate={() => undefined} onAuthorizationRedirect={() => setHandoff({ destination: fixture.destination(), count: (handoff?.count ?? 0) + 1 })} />
    </MemoryRouter>}
  </StoryWorkspace>;
}
const meta = { title: "Vxpipe/Console/Integrations/OAuth return", component: Preview,
  args: { theme: "dark" }, argTypes: { theme: { control: "select", options: ["dark", "light"] } },
  parameters: { layout: "fullscreen", docs: { description: { component: "Production OAuth return with a synthetic tab-local draft and in-memory HTTP responses." } } },
} satisfies Meta<typeof Preview>;
export default meta;
type Story = StoryObj<typeof meta>;
export const Denied: Story = {};
export const Connected: Story = { args: { connected: true } };
export const ExpiredCursor: Story = { args: { expiredCursor: true } };
export const RetainedDenied: Story = { args: { retained: true } };
export const RetainedOutage: Story = { args: { retained: true, recoveryOutage: true } };
