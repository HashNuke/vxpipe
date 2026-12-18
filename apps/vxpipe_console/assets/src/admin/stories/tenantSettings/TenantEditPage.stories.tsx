import type { Meta, StoryObj } from "@storybook/react-vite";
import { expect, userEvent, within } from "storybook/test";
import { NavigationJourney } from "../../navigation/NavigationJourney";

const meta = {
  title: "Vxpipe/Console/Tenant Settings/Edit tenant",
  component: NavigationJourney,
  parameters: {
    layout: "fullscreen",
    docs: {
      description: {
        component:
          "Edit a tenant's name and timezone. Copy the tenant key below the form. Saving returns to the directory with a confirmation.",
      },
    },
  },
  argTypes: { webhookOutcome: { control: "select", options: ["ready", "pending", "error"] } },
  args: { initialPath: "/tenants/acme_demo_000001/edit", webhookOutcome: "ready" },
} satisfies Meta<typeof NavigationJourney>;
export default meta;
type Story = StoryObj<typeof meta>;

export const Edit: Story = {};
export const Invalid: Story = {
  args: {
    initialPath: "/tenants/acme_demo_000001/edit",
  },
  play: async ({ canvasElement }) => {
    const canvas = within(canvasElement as HTMLElement);
    const name = await canvas.findByLabelText("Tenant name");
    await userEvent.clear(name);
    await userEvent.type(name, "AB");
    const timezone = canvas.getByRole("combobox", { name: "Timezone" });
    const selection = timezone.textContent;
    await userEvent.click(timezone);
    const search = await canvas.findByRole("combobox", { name: "Search timezones" });
    await userEvent.type(search, "9999999999999");
    await expect(await canvas.findByText("No matching timezones.")).toBeVisible();
    await userEvent.keyboard("{Escape}");
    await expect(timezone.textContent).toBe(selection);
    await expect(canvas.getByRole("button", { name: "Save changes" })).toBeDisabled();
    await expect(canvas.getByText("Tenant name must be at least 3 characters.")).toBeVisible();
  },
};
export const Saved: Story = {
  play: async ({ canvasElement }) => {
    const canvas = within(canvasElement);
    const name = await canvas.findByLabelText("Tenant name");
    await userEvent.clear(name);
    await userEvent.type(name, "Acme Support");
    await userEvent.click(canvas.getByRole("button", { name: "Save changes" }));
    await expect(await canvas.findByRole("status", {name: "Notification"})).toHaveTextContent("Tenant changes saved.");
  },
};
export const SaveError: Story = { args: { initialPath: "/tenants/acme_demo_000001/edit", tenantEditOutcome: "error" } };
export const Unavailable: Story = { args: { initialPath: "/tenants/acme_demo_000001/edit", tenantEditOutcome: "unavailable" } };
export const NoPermission: Story = { args: { initialPath: "/tenants/acme_demo_000001/edit", persona: "member" } };
