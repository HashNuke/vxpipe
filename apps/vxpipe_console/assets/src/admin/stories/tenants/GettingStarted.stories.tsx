import { expect, userEvent, within } from "storybook/test";
import { SetupStory } from "../SetupStory";
import type { Meta, StoryObj } from "@storybook/react-vite";
import { tenants } from "../../authentication/fixtures";
import { workspaceMeta } from "../workspaceMeta";

const meta = { ...workspaceMeta, title: "Vxpipe/Console/Tenants/Getting started", args: { ...workspaceMeta.args, initialPath: "/getting-started", initialTenants: [{ ...tenants[0], name: "Demo" }, ...tenants.slice(1)] } } satisfies Meta<typeof workspaceMeta.component>;
export default meta;
type Story = StoryObj<typeof meta>;

export const GettingStarted: Story = {};

export const PlatformMcp: Story = {
  play: async ({ canvasElement }) => {
    const canvas = within(canvasElement);
    await expect(await canvas.findByRole("button", { name: "Connect MCP" })).toBeEnabled();
    await userEvent.click(canvas.getByRole("button", { name: "Platform MCP" }));
    await expect(canvas.getByRole("heading", { name: /Use a coding agent/ })).toHaveFocus();
    await expect(canvas.getByRole("button", { name: "Back to services" })).toBeVisible();
    await expect(canvas.getByRole("button", { name: "Services" })).toBeEnabled();
    await expect(canvas.getByRole("button", { name: "Copy MCP URL" })).toBeVisible();
    await expect(canvas.getByRole("button", { name: "Go to dashboard" })).toBeEnabled();
  },
};

export const CreatingTenant: Story = {
  parameters: { controls: { include: ["theme"] } },
  render: ({ theme = "dark" }) => <SetupStory key={theme} theme={theme} scenario="creating-tenant" />,
};

export const Unavailable: Story = {
  parameters: { controls: { include: ["theme"] } },
  render: ({ theme = "dark" }) => <SetupStory key={theme} theme={theme} scenario="unavailable" />,
};

export const FirstInstallation: Story = {
  args: { initialPath: "/tenants", initialTenants: [], theme: "light" },
  play: async ({ canvasElement }) => {
    const canvas = within(canvasElement);
    await expect(await canvas.findByRole("heading", { name: "We created a demo tenant" })).toBeVisible();
    await expect(canvas.getByRole("heading", { name: "Connect your services" })).toBeVisible();
  },
};
