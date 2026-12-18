import type { Meta, StoryObj } from "@storybook/react-vite";
import { useEffect, useMemo, useState } from "react";
import { MemoryRouter } from "react-router";
import { userEvent, within } from "storybook/test";
import { IntegrationsApp } from "../../IntegrationsApp";
import { StoryWorkspace } from "../stories/StoryWorkspace";
import type { Theme } from "../authentication/types";
import { fixtureTenant, tenantDirectoryFixture } from "../stories/tenantDirectoryFixture";
import { saveOAuthDraft } from "./oauthDraft";

type Scenario = "custom" | "listed" | "connected" | "cancelled_oauth";
const endpoint = "https://calendar.example.test/mcp";
const path = "/t/fixture/services";
function fixture(scenario: Scenario) {
  const directory = tenantDirectoryFixture();
  let connected = scenario === "connected";
  let generation = 7;
  const record = () => ({ id: "retained", endpoint, tenant_key: "fixture", server_name: "Calendar tools",
    auth_method: scenario === "cancelled_oauth" ? "oauth" : "bearer", generation,
    status: connected ? "connected" : "revoked", tool_count: 2, can_edit: true,
    ...(scenario === "listed" ? { directory_id: "fixture/calendar", directory_entry: {
      directory_id: "fixture", integration_id: "calendar", revision: 1, name: "Calendar tools", endpoint,
      authentication: { type: "bearer" }, setup_notes: "Use a fresh Calendar access token to reconnect your tools." } } : {}) });
  const request = async (url: RequestInfo | URL, init?: RequestInit) => {
    const path = String(url); const body = init?.body ? JSON.parse(String(init.body)) : {};
    if (path.endsWith("/mcp-discovery")) return Response.json({ discovery: { endpoint: body.endpoint, revision: body.revision,
      outcome: scenario === "cancelled_oauth" ? "oauth" : "unknown", suggested_method: scenario === "cancelled_oauth" ? "dcr" : null,
      supported_grants: ["authorization_code"], resource: { resource: endpoint },
      oauth_client: { callback_url: "https://console.example.test/oauth/mcp/callback", client_id: "https://console.example.test/oauth/client-metadata.json" },
      oauth: { issuer: "https://auth.example.test", registration_endpoint: "https://auth.example.test/register", authorization_endpoint: "https://auth.example.test/authorize",
        token_endpoint: "https://auth.example.test/token", token_endpoint_auth_methods_supported: ["none"] } } });
    if (init?.method === "POST" && path.endsWith("/mcp-connections")) return Response.json({ error: {
      code: connected ? "mcp_connection_exists" : "mcp_reconnect_required", connection_id: "retained", generation } }, { status: 409 });
    if (path.endsWith("/oauth")) {
      return Response.json({ authorization_url: "https://auth.example.test/authorize", attempt_id: "fixture", connection_id: "retained" });
    }
    if (!path.includes("/mcp-connections/")) return directory(url, init, connected ? [record()] : []);
    if (path.endsWith("/reconnect") || init?.method === "DELETE") generation++;
    if (path.endsWith("/reconnect")) connected = true;
    if (init?.method === "DELETE") connected = false;
    return Response.json({ connection: { ...record(),
      ...(scenario === "cancelled_oauth" ? { oauth: { registration_method: "dcr", grant_type: "authorization_code", auth_method: "none" } } : {}),
      tools: [{ name: "list_events" }, { name: "create_event" }] } });
  };
  return Object.assign(request, {
    completeAuthorization() {
      connected = true;
      generation++;
    },
  });
}

function Preview({ theme = "dark", scenario = "custom" }: { theme?: Theme; scenario?: Scenario }) {
  const fetchImpl = useMemo(() => fixture(scenario), [scenario]);
  const cancelled = scenario === "cancelled_oauth";
  const [ready, setReady] = useState(false);
  const [handoff, setHandoff] = useState(0);
  useEffect(() => {
    if (cancelled) saveOAuthDraft({ actorId: "fixture-actor", tenantKey: "fixture", attemptId: "cancelled",
      connectionId: "retained", returnTo: path, draft: { endpoint, method: "dcr", generation: 7 } });
    setReady(true);
  }, [cancelled]);
  const initial = handoff ? path + "?mcp=connected&mcp_attempt=fixture"
    : cancelled ? path + "?mcp=denied&mcp_attempt=cancelled" : path;
  return <StoryWorkspace path={path} tenant={fixtureTenant} theme={theme}>
    {ready && <MemoryRouter key={handoff} initialEntries={[initial]}>
      <IntegrationsApp scope={{ kind: "tenant", tenantKey: "fixture", tenantName: "Fixture" }}
        actorId="fixture-actor" csrfToken="fixture" canEdit canManageMcps fetchImpl={fetchImpl}
        onNavigate={() => undefined} onAuthorizationRedirect={() => { fetchImpl.completeAuthorization(); setHandoff(value => value + 1); }} />
    </MemoryRouter>}
  </StoryWorkspace>;
}
const meta = { title: "Vxpipe/Console/Integrations/Production reconnect recovery", component: Preview,
  args: { theme: "dark" }, argTypes: { theme: { control: "select", options: ["dark", "light"] } },
  play: async ({ canvasElement, args }) => {
    if (args.scenario === "cancelled_oauth") return;
    await userEvent.click(await within(canvasElement).findByRole("button", { name: "Connect MCP" }));
    const dialog = within(await within(canvasElement.ownerDocument.body).findByRole("dialog"));
    await userEvent.type(await dialog.findByLabelText("MCP server URL"), endpoint);
    await userEvent.selectOptions(dialog.getByLabelText("Authentication Type"), "none");
    await userEvent.click(dialog.getByRole("button", { name: "Connect" }));
    if (args.scenario === "connected") await dialog.findByRole("button", { name: "Manage existing connection" });
    else await userEvent.click(await dialog.findByRole("button", { name: "Review reconnect" }));
  },
  parameters: { layout: "fullscreen" } } satisfies Meta<typeof Preview>;
export default meta;
type Story = StoryObj<typeof meta>;
export const Custom: Story = {};
export const AcceptedListing: Story = { args: { scenario: "listed" } };
export const ConnectedDuplicate: Story = { args: { scenario: "connected" } };
export const CancelledOAuth: Story = { args: { scenario: "cancelled_oauth" } };
