import { SetupStory } from "../SetupStory";
import type { Meta, StoryObj } from "@storybook/react-vite";
import { tenants } from "../../authentication/fixtures";
import { workspaceMeta } from "../workspaceMeta";

const meta = { ...workspaceMeta, title: "Vxpipe/Console/Tenants/Getting started", args: { ...workspaceMeta.args, initialPath: "/getting-started", initialTenants: [{ ...tenants[0], name: "Demo" }, ...tenants.slice(1)] } } satisfies Meta<typeof workspaceMeta.component>;
export default meta;
type Story = StoryObj<typeof meta>;

export const GettingStarted: Story = {};

export const CreatingTenant: Story = {
  parameters: { controls: { include: ["theme"] } },
  render: ({ theme = "dark" }) => <SetupStory key={theme} theme={theme} scenario="creating-tenant" />,
};

export const Unavailable: Story = {
  parameters: { controls: { include: ["theme"] } },
  render: ({ theme = "dark" }) => <SetupStory key={theme} theme={theme} scenario="unavailable" />,
};
