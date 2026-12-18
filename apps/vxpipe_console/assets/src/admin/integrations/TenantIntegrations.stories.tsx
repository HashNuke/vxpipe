import type { Meta, StoryObj } from "@storybook/react-vite";
import { useMemo } from "react";
import { MemoryRouter } from "react-router";
import { IntegrationsApp } from "../../IntegrationsApp";
import { StoryWorkspace } from "../stories/StoryWorkspace";
import { fixtureTenant as tenant, tenantDirectoryFixture } from "../stories/tenantDirectoryFixture";
import type { Theme } from "../authentication/types";

function Preview({ theme = "dark", connected = false, readOnly = false, inventoryDelay = 0, inherited = false }: {
  theme?: Theme; connected?: boolean; readOnly?: boolean; inventoryDelay?: number; inherited?: boolean;
}) {
  const fetchImpl = useMemo(() => tenantDirectoryFixture({ connected, readOnly, inventoryDelay, inherited }), [connected, readOnly, inventoryDelay, inherited]);
  return <StoryWorkspace path="/t/fixture/services" tenant={tenant} theme={theme}><MemoryRouter initialEntries={["/t/fixture/services"]}>
    <IntegrationsApp scope={{ kind: "tenant", tenantKey: "fixture", tenantName: "Fixture" }} csrfToken="fixture" canEdit={!readOnly} canManageMcps={!readOnly} fetchImpl={fetchImpl} onNavigate={() => undefined} />
  </MemoryRouter></StoryWorkspace>;
}
const meta = { title: "Vxpipe/Console/Integrations/Connections", component: Preview,
  args: { theme: "dark" }, argTypes: { theme: { control: "select", options: ["dark", "light"] } },
  parameters: { layout: "fullscreen", docs: { description: { component: "Tenant connections with inherited provider access, saved MCP connections, delayed loading and read-only permissions. All data is local." } } },
} satisfies Meta<typeof Preview>;
export default meta;
type Story = StoryObj<typeof meta>;
export const Connect: Story = {};
export const SlowNavigation: Story = { args: { connected: true, inventoryDelay: 3000 } };
export const Connected: Story = { args: { connected: true } };
export const ReadOnly: Story = { args: { connected: true, readOnly: true } };

export const InheritedNative: Story = { args: { inherited: true } };
