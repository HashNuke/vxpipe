import type { Meta, StoryObj } from "@storybook/react-vite";
import { useMemo } from "react";
import { MemoryRouter } from "react-router";
import { StoryWorkspace } from "../stories/StoryWorkspace";
import { IntegrationsApp } from "../../IntegrationsApp";
import { listedDirectoryFixture } from "./listedDirectoryFixture";
import type { Theme } from "../authentication/types";
import type { McpDirectoryEntry, McpRecipe } from "./listedMcp";

type Authentication = "api_key" | "bearer" | "basic" | "none";
function fixture(authentication: Authentication, connected: boolean, readOnly: boolean, outage: boolean) {
    const recipe: McpRecipe = authentication === "api_key" ? { type: "api_key", header_name: "X-Calendar-Key" } : { type: authentication };
    const entry: McpDirectoryEntry = { directory_id: "fixture-directory", integration_id: "calendar", revision: 1,
      name: "Calendar tools", endpoint: "https://calendar.example.test/mcp", authentication: recipe,
      setup_notes: "Create credentials in your Calendar account, then enter them below.",
      setup_url: "https://calendar.example.test/settings", documentation_url: "https://calendar.example.test/docs" };
    return listedDirectoryFixture(entry, connected, readOnly, outage);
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
