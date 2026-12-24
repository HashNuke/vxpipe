import type { Meta, StoryObj } from "@storybook/react-vite";
import { useMemo, useState } from "react";
import { MemoryRouter } from "react-router";
import { IntegrationsApp } from "../../IntegrationsApp";
import { listedDirectoryFixture } from "./listedDirectoryFixture";
import { StoryWorkspace } from "../stories/StoryWorkspace";
import { userEvent, within } from "storybook/test";
import type { McpListing } from "./listedMcp";

type Registration = "discover" | "cimd" | "dcr" | "preregistered";
type Discovery = "complete" | "partial" | "multiple" | "missing_resource";
function Preview({ environment = false, theme = "dark", registration = "cimd", discovery = "complete", saved = false }: {
  environment?: boolean; theme?: "light" | "dark"; registration?: Registration; discovery?: Discovery; saved?: boolean;
}) {
  const [handoff, setHandoff] = useState(0);
  const listing = useMemo<McpListing>(() => ({
    reference: { directory_id: "fixture", integration_id: "calendar", entry_revision: 1, page: { scope: "tenant", limit: 20 } },
    entry: { directory_id: "fixture", integration_id: "calendar", revision: 1, name: "Calendar tools", endpoint: "https://calendar.example.test/mcp",
      authentication: { type: "oauth2", registration }, setup_notes: "Sign in to your Calendar account to connect its tools." },
  }), [registration]);
  const directory = useMemo(() => listedDirectoryFixture(listing.entry, saved, false, saved, environment ? "environment" : "fixed"), [listing, saved, environment]);
  const fetchImpl = useMemo(() => async (url: RequestInfo | URL, init?: RequestInit) => {
    const body = init?.body ? JSON.parse(String(init.body)) : {};
    if (String(url).endsWith("/mcp-discovery") && (body.listing || body.connection_id)) {
      const endpoint = body.endpoint_choice ?? listing.entry.endpoint;
      const partial = discovery === "partial" && !body.issuer;
      const multiple = discovery === "multiple" && !body.issuer;
      const issuer = body.issuer ?? "https://auth.example.test";
      return Response.json({ discovery: { endpoint, revision: body.revision, ...(body.listing ? { listing: { ...listing.entry, endpoint } } : {}),
        ...(body.connection_id ? { connection_id: body.connection_id, generation: body.generation, oauth_registration: { method: "dcr", reusable: true } } : {}),
        outcome: partial ? "partial" : multiple ? "issuer_required" : "oauth", suggested_method: partial || multiple ? null : "cimd",
        supported_grants: partial || multiple ? [] : ["authorization_code"],
        issuers: discovery === "multiple" ? ["https://auth.example.test", "https://other.example.test"] : [issuer],
        ...(discovery === "missing_resource" ? {} : { resource: { resource: endpoint } }),
        oauth_client: { callback_url: "https://console.example.test/oauth/mcp/callback", client_id: "https://console.example.test/oauth/client-metadata.json" },
        oauth: partial || multiple ? null : { issuer, authorization_endpoint: `${issuer}/authorize`, token_endpoint: `${issuer}/token`,
          registration_endpoint: `${issuer}/register`, client_id_metadata_document_supported: true,
          token_endpoint_auth_methods_supported: ["none", "client_secret_basic"] },
      } });
    }
    if (init?.method === "POST" && (String(url).endsWith("/oauth") || String(url).endsWith("/mcp-oauth"))) {
      return Response.json({ authorization_url: "https://auth.example.test/authorize", attempt_id: "fixture", connection_id: "fixture-listed" });
    }
    return directory(url, init);
  }, [listing, directory, discovery]);
  const path = saved ? "/t/fixture/services" : "/t/fixture/services/calendar";
  return <StoryWorkspace path={path} tenant={{ key: "fixture", name: "Fixture" }} theme={theme}>
    <MemoryRouter initialEntries={[path]}>
      <IntegrationsApp key={handoff} scope={{ kind: "tenant", tenantKey: "fixture", tenantName: "Fixture" }}
        csrfToken="fixture" canEdit canManageMcps fetchImpl={fetchImpl}
        onNavigate={() => undefined} onAuthorizationRedirect={() => setHandoff(value => value + 1)} />
    </MemoryRouter>
  </StoryWorkspace>;
}
const meta = { title: "Vxpipe/Console/Integrations/Listed OAuth", component: Preview,
  args: { theme: "dark" }, argTypes: { theme: { control: "select", options: ["dark", "light"] } },
  play: async ({ canvasElement, args }) => {
    const trigger = args.saved ? "Manage Calendar tools" : "Connect Calendar tools";
    await userEvent.click(await within(canvasElement).findByRole("button", { name: trigger }));
  },
  parameters: { layout: "fullscreen", docs: { description: { component: "Fixed listed OAuth forms using in-memory discovery and consent responses. No real HTTP or credentials." } } },
} satisfies Meta<typeof Preview>;
export default meta;
type Story = StoryObj<typeof meta>;
export const Cimd: Story = {};
export const Dcr: Story = { args: { registration: "dcr" } };
export const RegisteredClient: Story = { args: { registration: "preregistered" } };
export const PartialDiscovery: Story = { args: { discovery: "partial" } };
export const MultipleIssuers: Story = { args: { discovery: "multiple" } };
export const MissingResource: Story = { args: { discovery: "missing_resource" } };
export const SavedDuringOutage: Story = { args: { saved: true, registration: "dcr" } };
export const Environment: Story = { args: { environment: true } };
