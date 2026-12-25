import { expect, userEvent, within } from "storybook/test";
import type { Meta, StoryObj } from "@storybook/react-vite";
import { NavigationJourney } from "../../navigation/NavigationJourney";

const meta = { title: "Vxpipe/Console/Tenants/Create tenant", component: NavigationJourney, parameters: { layout: "fullscreen" }, args: { initialPath: "/tenants/new" } } satisfies Meta<typeof NavigationJourney>;
export default meta;
type Story = StoryObj<typeof meta>;
export const Default: Story = {};
export const NoPermission: Story = { args: { persona: "member" } };

export const CreationError: Story = { args: { creationOutcome: "error" } };
export const Submitting: Story = { args: { creationOutcome: "pending" } };
export const MetadataOnly: Story = { args: { identity: {
  directoryAccess: true,
  role: { id: "creator", name: "Tenant creator", kind: null, grants: [{ permission: "tenants.write", scope: "installation" }] },
  user: { id: "creator", email: "creator@example.test", enabled: true, roleId: "creator", memberships: [] },
} } };

export const GuidedSetup: Story = {
  args: { theme: "light" },
  play: async ({ canvasElement }) => {
    const canvas = within(canvasElement);
    await userEvent.type(canvas.getByLabelText("Give your tenant a name"), "Customer Support");
    await userEvent.click(canvas.getByRole("button", { name: "Create tenant" }));
    await expect(await canvas.findByRole("heading", { name: "Customer Support is ready" })).toBeVisible();
    await expect(canvas.queryByText("Demo tenant")).not.toBeInTheDocument();
    await expect(canvas.getByRole("button", { name: "Connect MCP" })).toBeEnabled();
  },
};
