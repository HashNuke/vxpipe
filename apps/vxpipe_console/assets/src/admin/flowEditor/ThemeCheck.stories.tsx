import type { Meta, StoryObj } from "@storybook/react-vite";
import { expect, userEvent, waitFor, within } from "storybook/test";
import editor from "./flow_editor.stories";

const meta = {
  title: "Vxpipe/Console/Flow Editor/components/Theme check",
  component: editor.component,
  decorators: editor.decorators,
  parameters: editor.parameters,
  args: { theme: "dark", scenario: "invalid" },
  argTypes: { theme: { control: "select", options: ["dark", "light"] } },
} satisfies Meta<typeof editor.component>;
export default meta;
type Story = StoryObj<typeof meta>;

export const Default: Story = {
  play: async ({ canvasElement, args }) => {
    const body = within(canvasElement.ownerDocument.body);
    await expect(canvasElement.ownerDocument.body).toHaveAttribute("data-admin-editor-theme", args.theme);
    await expect(body.getByRole("button", { name: "2 issues" })).toBeVisible();
    await userEvent.click(body.getByRole("button", { name: "Edit flow name" }));
    const dialog = within(await body.findByRole("dialog", { name: "Edit flow name" }));
    await waitFor(() => expect(dialog.getByRole("textbox", { name: "Flow name" })).toHaveFocus());
    await userEvent.keyboard("{Escape}");
    await userEvent.click(await body.findByRole("button", { name: "Call settings" }));
    const connection = await body.findByRole("combobox", { name: "Incoming connection" });
    await userEvent.click(connection);
    await body.findByRole("option", { name: /WebRTC/ });
    await userEvent.keyboard("{Escape}");
    await waitFor(() => expect(connection).toHaveFocus());
  },
};
