import { StoryWorkspace } from "../stories/StoryWorkspace";
import { SipAccounts } from "./SipAccounts";
import { userEvent, within } from "storybook/test";
import type { Meta, StoryObj } from "@storybook/react-vite";
import { SipReview } from "./SipReview";
import "../admin.css";

const meta = {
  title: "Vxpipe/Console/Integrations/SIP accounts",
  component: SipReview,
  parameters: { layout: "fullscreen" },
} satisfies Meta<typeof SipReview>;
export default meta;
type Story = StoryObj<typeof meta>;

export const Integrations: Story = { args: { page: "integrations" } };
export const AddAccount: Story = {
  args: { page: "integrations" },
  play: async ({ canvasElement }) => {
    await userEvent.click(await within(canvasElement).findByRole("button", { name: "Connect SIP" }));
  },
};
export const ManageAccount: Story = {
  args: { page: "integrations" },
  play: async ({ canvasElement }) => {
    const canvas = within(canvasElement);
    await userEvent.click(await canvas.findByRole("button", { name: "Manage Library" }));
  },
};

const tenant = { key: "tenant-a", name: "City Library", timezone: "UTC" };
const account = {
  id: "4a837799-754a-457e-b11a-4226f4a8f3d9",
  name: "Library",
  server: "pbx.example.test",
  port: "5061",
  username: "2001",
  extension: "2001",
  version: 2,
  flows: 1,
};
export function AccountDirectory() {
  return (
    <StoryWorkspace tenant={tenant} path="/t/tenant-a/services">
      <SipAccounts accounts={[account]} tenantKey={tenant.key} />
    </StoryWorkspace>
  );
}
