import { userEvent, within } from "storybook/test";
import type { Meta, StoryObj } from "@storybook/react-vite";
import { SipReview } from "./SipReview";
import "../admin.css";

const meta = {
  title: "Vxpipe/Console/Asterisk SIP",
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
async function openSettings(canvasElement: HTMLElement) {
  const body = within(canvasElement.ownerDocument.body);
  await userEvent.click(await body.findByRole("button", { name: "Call settings" }));
  return body.findByRole("combobox", { name: "Incoming connection" });
}
export const Incoming: Story = {
  args: { page: "incoming" },
  play: async ({ canvasElement }) => {
    await openSettings(canvasElement);
  },
};
export const IncomingPicker: Story = {
  args: { page: "incoming" },
  play: async ({ canvasElement }) => {
    await userEvent.click(await openSettings(canvasElement));
  },
};
export const IncomingTelnyx: Story = {
  args: { page: "incoming" },
  play: async ({ canvasElement }) => {
    await userEvent.click(await openSettings(canvasElement));
    const body = within(canvasElement.ownerDocument.body);
    await userEvent.click(await body.findByRole("option", { name: /Telnyx/ }));
  },
};
export const IncomingTwilio: Story = {
  args: { page: "incoming", twilioConnected: true },
  play: async ({ canvasElement }) => {
    await userEvent.click(await openSettings(canvasElement));
    const body = within(canvasElement.ownerDocument.body);
    await userEvent.click(await body.findByRole("option", { name: /Twilio/ }));
  },
};
export const Calls: Story = { args: { page: "calls" } };
export const AudioQuality: Story = { args: { page: "calls", metrics: true } };
export const AudioQualityFilters: Story = {
  args: { page: "calls", details: true },
  play: async ({ canvasElement }) => {
    const canvas = within(canvasElement);
    await userEvent.click(await canvas.findByRole("button", { name: "Filters" }));
  },
};

async function openTransfer(canvasElement: HTMLElement, provider?: string) {
  const body = within(canvasElement.ownerDocument.body);
  await userEvent.click(await body.findByRole("button", { name: "Add human" }));
  await userEvent.click(await body.findByRole("combobox", { name: "Transfer connection" }));
  if (provider) await userEvent.click(await body.findByRole("option", { name: new RegExp(provider) }));
  return body;
}

export const HumanPicker: Story = {
  args: { page: "incoming", telnyxEntry: true },
  play: async ({ canvasElement }) => {
    await openTransfer(canvasElement);
  },
};
export const HumanCallerId: Story = {
  args: { page: "incoming", telnyxEntry: true },
  play: async ({ canvasElement }) => {
    await openTransfer(canvasElement, "Telnyx");
  },
};
export const HumanTwilio: Story = {
  args: { page: "incoming", telnyxEntry: true, twilioConnected: true },
  play: async ({ canvasElement }) => {
    await openTransfer(canvasElement, "Twilio");
  },
};
export const HumanDestination: Story = {
  args: { page: "incoming", telnyxEntry: true },
  play: async ({ canvasElement }) => {
    const body = await openTransfer(canvasElement, "Telnyx");
    await userEvent.click(await body.findByRole("button", { name: "Use service" }));
    await userEvent.type(await body.findByRole("textbox", { name: /Phone number/ }), "+12025550183");
    await userEvent.click(body.getByText("Human destination"));
  },
};

export const ConnectedTransfer: Story = {
  args: { page: "incoming", telnyxEntry: true, connectedTransfer: true },
  play: async ({ canvasElement }) => {
    const body = within(canvasElement.ownerDocument.body);
    await userEvent.click(await body.findByText("Front desk"));
  },
};
