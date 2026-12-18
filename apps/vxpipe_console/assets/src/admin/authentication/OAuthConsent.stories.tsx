import type { Meta, StoryObj } from "@storybook/react-vite";
import { expect, fn, userEvent, within } from "storybook/test";
import { OAuthConsentStory } from "./OAuthConsentStory";

const meta = {
  title: "Vxpipe/Console/Authentication/MCP authorization",
  component: OAuthConsentStory,
  args: { theme: "dark", initialStep: "consent", clientKind: "cimd", branding: "provided", access: "assigned", longContent: false },
  argTypes: {
    theme: { control: "select", options: ["dark", "light"] },
    initialStep: { control: "select", options: ["consent", "unavailable"] },
    clientKind: { control: "select", options: ["cimd", "dcr"] },
    branding: { control: "select", options: ["provided", "missing", "broken"] },
    access: { control: "select", options: ["assigned", "all-tenants", "empty"] },
  },
  parameters: {
    layout: "fullscreen",
    docs: { description: { component: "Shared production consent and recovery presentation. Codex branding uses public CIMD metadata; account, tenant and permissions are fixtures. Storybook records the decision and stops at the Console saving state without authorization requests or external navigation." } },
  },
  render: (args) => <OAuthConsentStory key={JSON.stringify(args)} {...args} />,
} satisfies Meta<typeof OAuthConsentStory>;
export default meta;
type Story = StoryObj<typeof meta>;

export const ReviewRequest: Story = {};
export const AllowFlow: Story = { args: { onDecision: fn() }, play: async ({ canvasElement, args }) => {
  const canvas = within(canvasElement);
  await userEvent.click(canvas.getByRole("button", { name: "Allow connection" }));
  await expect(canvas.getByRole("status")).toHaveTextContent("Saving your choice…");
  await expect(args.onDecision).toHaveBeenCalledWith("approve");
} };
export const DenyFlow: Story = { args: { onDecision: fn() }, play: async ({ canvasElement, args }) => {
  const canvas = within(canvasElement);
  await userEvent.click(canvas.getByRole("button", { name: "Deny" }));
  await expect(canvas.getByRole("status")).toHaveTextContent("Saving your choice…");
  await expect(args.onDecision).toHaveBeenCalledWith("deny");
} };
export const DcrWithoutBranding: Story = { name: "DCR · no optional branding", args: { clientKind: "dcr" } };
export const MissingLogo: Story = { args: { branding: "missing" } };
export const BrokenLogo: Story = { args: { branding: "broken" } };
export const AllTenants: Story = { args: { access: "all-tenants" } };
export const NoPermissions: Story = { args: { access: "empty" } };
export const RequestUnavailable: Story = { args: { initialStep: "unavailable" } };
export const LongClientName: Story = { args: { longContent: true } };
export const Light: Story = { args: { theme: "light" } };
