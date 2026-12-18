import type { Meta, StoryObj } from "@storybook/react-vite";
import { useMemo, useState } from "react";
import { MemoryRouter } from "react-router";
import { userEvent, within } from "storybook/test";
import { IntegrationsApp } from "../../IntegrationsApp";
import type { Theme } from "../authentication/types";
import { fixtureTenant, tenantDirectoryFixture } from "../stories/tenantDirectoryFixture";
import { StoryWorkspace } from "../stories/StoryWorkspace";
import type { OAuthMethod } from "./oauthForm";

function customFixture(manage: boolean, readOnly: boolean, unsupportedOAuth: boolean, oauthMethod: OAuthMethod | undefined, machine: boolean) {
  const directory = tenantDirectoryFixture({ readOnly });
  let saved = manage;
  let generation = 1;
  let endpoint = "https://mcp.example.test/mcp";
  let method = manage ? "bearer" : "none";
  let oauth: { registration_method: string; grant_type: string; auth_method: string } | undefined;
  const record = () => ({ id: "fixture", tenant_key: fixtureTenant.key, endpoint,
    server_name: "Fixture tools", auth_method: method, oauth, credential_fields: method === "bearer" ? ["bearer_token"] : [], generation, status: "connected", tool_count: 2, can_edit: !readOnly });
  return async (input: RequestInfo | URL, init?: RequestInit) => {
    if (unsupportedOAuth && String(input).endsWith("mcp-discovery")) {
      const body = JSON.parse(String(init?.body));
      return Response.json({ discovery: { endpoint: body.endpoint, revision: body.revision,
        outcome: "unsupported_oauth", suggested_method: null } });
    }
    if (oauthMethod && String(input).endsWith("mcp-discovery")) {
      const body = JSON.parse(String(init?.body));
      return Response.json({ discovery: { ...body, outcome: "oauth", suggested_method: oauthMethod,
        supported_grants: machine ? ["client_credentials"] : ["authorization_code", "client_credentials"],
        issuers: ["https://auth.example.test"], resource: { scopes_supported: ["tools.read"] },
        oauth_client: { callback_url: "https://console.example.test/oauth/mcp/callback", client_id: "https://console.example.test/oauth/client-metadata.json" },
        oauth: { issuer: "https://auth.example.test", authorization_endpoint: "https://auth.example.test/authorize", token_endpoint: "https://auth.example.test/token",
          registration_endpoint: "https://auth.example.test/register", client_id_metadata_document_supported: true,
          token_endpoint_auth_methods_supported: ["none", "client_secret_basic", "client_secret_post", "private_key_jwt"], token_endpoint_auth_signing_alg_values_supported: ["RS256", "ES256"] } } });
    }
    if (/\/(mcp-)?oauth$/.test(String(input))) return Response.json({ authorization_url: "https://auth.example.test/authorize?state=fixture", attempt_id: "fixture-attempt", connection_id: "fixture" });
    const path = String(input);
    const body = init?.body ? JSON.parse(String(init.body)) : {};
    if (path.endsWith("/mcp-discovery")) return Response.json({ discovery: {
      ...body, outcome: "anonymous", suggested_method: "none", server_name: "Fixture tools",
    } });
    if (!path.includes("/mcp-connections")) return directory(input, init, saved ? [record()] : []);
    if (!init?.method) return Response.json({ connection: { ...record(), tools: [{ name: "list_events" }, { name: "create_event" }] } });
    if (body.endpoint) endpoint = body.endpoint;
    if (body.auth_method) {
      oauth = body.auth_method === "own_client" ? { registration_method: "own_client",
        grant_type: body.credentials.grant_type, auth_method: body.credentials.client_auth_method } : undefined;
      method = oauth ? "oauth" : body.auth_method;
    }
    saved = init.method !== "DELETE";
    if (!body.refresh_tools) generation++;
    return Response.json({ connection: { ...record(), status: saved ? "connected" : "revoked" } }, { status: init.method === "POST" ? 201 : 200 });
  };
}

function Preview({ theme = "dark", manage = false, readOnly = false, unsupportedOAuth = false, oauthMethod, machine = false }: { theme?: Theme; manage?: boolean; readOnly?: boolean; unsupportedOAuth?: boolean; oauthMethod?: OAuthMethod; machine?: boolean }) {
  const fetchImpl = useMemo(() => customFixture(manage, readOnly, unsupportedOAuth, oauthMethod, machine),
    [manage, readOnly, unsupportedOAuth, oauthMethod, machine]);
  const [handoff, setHandoff] = useState(0);
  const path = "/t/fixture/services";
  return <StoryWorkspace path={path} tenant={fixtureTenant} theme={theme}>
    <MemoryRouter initialEntries={[path]}>
      <IntegrationsApp key={handoff} scope={{ kind: "tenant", tenantKey: "fixture", tenantName: "Fixture" }}
        csrfToken="fixture" canEdit={!readOnly} canManageMcps={!readOnly} fetchImpl={fetchImpl}
        onNavigate={() => undefined} onAuthorizationRedirect={() => setHandoff(value => value + 1)} />
    </MemoryRouter>
  </StoryWorkspace>;
}
const meta = { title: "Vxpipe/Console/Integrations/Production custom MCP", component: Preview,
  args: { theme: "dark" }, argTypes: { theme: { control: "select", options: ["dark", "light"] } },
  play: async ({ canvasElement, args }) => {
    const name = args.manage ? "Manage Fixture tools" : "Connect MCP";
    await userEvent.click(await within(canvasElement).findByRole("button", { name }));
    if (args.unsupportedOAuth || args.oauthMethod) {
      const dialog = within(await within(canvasElement.ownerDocument.body).findByRole("dialog"));
      await userEvent.type(await dialog.findByLabelText("MCP server URL"), "https://mcp.example.test/mcp");
      await dialog.findByText(args.unsupportedOAuth ? /does not support the OAuth security/ : "OAuth settings discovered.", {}, { timeout: 5000 });
    }
  },
  parameters: { layout: "fullscreen", docs: { description: { component: "Production dialog with local fixture responses. No real HTTP or saved credentials." } } },
} satisfies Meta<typeof Preview>;
export default meta;
type Story = StoryObj<typeof meta>;
export const Connect: Story = {};

export const Manage: Story = { args: { manage: true } };
export const ReadOnly: Story = { args: { manage: true, readOnly: true } };

export const UnsupportedOAuth: Story = { args: { unsupportedOAuth: true } };
export const OAuthCimd: Story = { args: { oauthMethod: "cimd" } };
export const OAuthDcr: Story = { args: { oauthMethod: "dcr" } };
export const OAuthOwnClient: Story = { args: { oauthMethod: "own_client" } };
export const OAuthMachine: Story = { args: { oauthMethod: "own_client", machine: true } };
