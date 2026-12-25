import type { Meta, StoryObj } from "@storybook/react-vite";
import { expect, waitFor, userEvent, within } from "storybook/test";
import page from "./flow_editor.stories";
import "../admin.css";

import { editorStoryFixture } from "./editorFixtures";
import { agent } from "./edits";
import type { Webhook } from "./webhook-client";
const destinations: Webhook[] = [
  { url: "https://example.com/crm", id: "234f0ee6-f751-46ba-aa0d-9e2eaac5c321" },
  { url: "https://example.com/verify", id: "40dc741f-6153-4f2c-aae8-92ccef51c321" },
];

function fixture(configured: boolean) {
  const document = structuredClone(editorStoryFixture);
  const intake = agent(document.flowDefinition, "intake");
  intake.name = "Intake";
  document.flowDefinition.participants.specialist!.name = "Appointment specialist";
  intake.variable_permissions = { crm_info: ["read"], appointment: ["read", "write"] };
  if (configured) intake.tools = { ...intake.tools, data_request: { type: "platform", tool: "data_request", conversation_mode: "non_blocking",
    settings: { url: destinations[0]!.url, timeout_seconds: 120, retry_limit: 1, success_field: { section: "crm_info", variable: "acquired" },
      protected_transfers: [] } } };
  document.flowDefinition.call_variables = { sections: {
    crm_info: { schema: { type: "object", properties: {
      acquired: { type: ["boolean", "null"] }, matched: { type: "boolean" }, customer_name: { type: "string" },
    } } },
    appointment: { schema: { type: "object", properties: {
      date: { type: "string" }, confirmed: { type: "boolean" },
      referral: { type: "object", properties: { verified: { type: ["boolean", "null"] } } },
    } } },
    billing: { schema: { type: "object", properties: { paid: { type: "boolean" } } } },
  } };
  return document;
}

const meta = {
  title: "Vxpipe/Console/Flow Editor/components/Data request",
  component: page.component,
  decorators: page.decorators,
  parameters: page.parameters,
  args: { ...page.args, dataDestinations: destinations, initialDocument: fixture(false) },
} satisfies Meta<typeof page.component>;
export default meta;
type Story = StoryObj<typeof meta>;

async function toolsPanel(canvas: HTMLElement) {
  const body = within(canvas.ownerDocument.body);
  await expect(await body.findByRole("heading", { name: "New Patient Appointment Intake" })).toBeVisible();
  await userEvent.click(await body.findByText("Intake", { selector: ".react-flow__node *" }));
  await userEvent.click(await body.findByRole("tab", { name: "Tools" }));
  return body;
}

export const Tools: Story = { play: async ({ canvasElement }) => { await toolsPanel(canvasElement); } };
export const Configure: Story = {
  play: async ({ canvasElement }) => {
    const body = await toolsPanel(canvasElement);
    await userEvent.click(await body.findByRole("button", { name: "Add tool" }));
    await userEvent.click(await body.findByRole("button", { name: "data_request" }));
    await expect(await body.findByRole("textbox", { name: /Webhook URL/ })).toBeRequired();
    await expect(body.getByRole("checkbox", { name: "Retry automatically after a timeout" })).toBeChecked();
    await expect(body.getByRole("button", { name: "Save tool" })).toBeDisabled();
  },
};
export const NoDestinations: Story = { ...Configure, args: { dataDestinations: [] } };
export const Enabled: Story = {
  args: { initialDocument: fixture(true) },
  play: async ({ canvasElement }) => {
    const body = await toolsPanel(canvasElement);
    await expect(await body.findByText("crm_info.acquired")).toBeVisible();
    await expect(body.queryByText(/example.com|120s|1 retry/)).toBeNull();
  },
};
export const Edit: Story = {
  args: Enabled.args,
  play: async ({ canvasElement }) => {
    const body = await toolsPanel(canvasElement);
    await userEvent.click(await body.findByRole("button", { name: "Edit data_request" }));
    await expect(await body.findByLabelText(/Webhook URL/)).toHaveValue(destinations[0]!.url);
    await expect(body.getByRole("checkbox", { name: "Retry automatically after a timeout" })).not.toBeChecked();
  },
};
export const AutomaticRetry: Story = {
  args: Enabled.args,
  play: async context => {
    await Edit.play!(context);
    const body = within(context.canvasElement.ownerDocument.body);
    const option = body.getByRole("checkbox", { name: "Retry automatically after a timeout" });
    await userEvent.click(option);
    await expect(option).toBeChecked();
    await expect(option).toHaveAccessibleDescription(/agent tells the caller/);
  },
};
export const NoRetries: Story = {
  play: async context => {
    await Configure.play!(context);
    const body = within(context.canvasElement.ownerDocument.body);
    const limit = body.getByRole("spinbutton", { name: "Retry limit" });
    await userEvent.clear(limit);
    await userEvent.type(limit, "0");
    const option = body.getByRole("checkbox", { name: "Retry automatically after a timeout" });
    await expect(option).toBeDisabled();
    await expect(option).not.toBeChecked();
  },
};
export const Search: Story = {
  args: Enabled.args,
  play: async context => {
    await Edit.play!(context);
    const body = within(context.canvasElement.ownerDocument.body);
    await userEvent.click(body.getByRole("combobox", { name: /Success field/ }));
    await waitFor(() => expect(body.getByRole("option", { name: "crm_info.acquired" })).toBeVisible());
    await expect(body.getByRole("option", { name: "appointment.confirmed" })).toBeVisible();
    await expect(body.queryByRole("option", { name: /paid|customer_name|date/ })).toBeNull();
  },
};

const legacy = fixture(true);
agent(legacy.flowDefinition, "intake").tools!.data_request!.settings!.export_approved = false;
export const ReviewSharing: Story = {
  args: { initialDocument: legacy },
  play: async ({ canvasElement }) => {
    const body = await toolsPanel(canvasElement);
    await expect(await body.findByText(/Review the shared sections/)).toBeVisible();
  },
};

export const NewWebhook: Story = {
  args: { initialDocument: fixture(true), dataDestinations: [] },
  play: async context => {
    await Edit.play!(context);
    const body = within(context.canvasElement.ownerDocument.body);
    await userEvent.click(body.getByRole("button", { name: "Save tool" }));
    await waitFor(() => expect(body.queryByRole("dialog")).toBeNull());
  },
};
