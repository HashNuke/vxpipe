import { userEvent, within } from "storybook/test";
import { NavigationJourney } from "../../navigation/NavigationJourney";
import type { Meta, StoryObj } from "@storybook/react-vite";
import { setupMeta } from "../setupMeta";

const meta = { ...setupMeta, title: "Vxpipe/Console/Platform Integrations/Directory" } satisfies Meta<typeof setupMeta.component>;
export default meta;
type Story = StoryObj<typeof meta>;

export const PlatformServices: Story = {
  args: { scenario: "platform-services" },
};
export const PlatformConfigured: Story = {
  args: { scenario: "platform-configured" },
};
export const PlatformTelnyx: Story = { args: { scenario: "platform-telnyx" },
  play: async ({ canvasElement }) => {
    await userEvent.click(await within(canvasElement).findByRole("button", { name: "Connect Telnyx" }));
  },
};
export const ReadOnlyPlatformServices: Story = { render: args => <NavigationJourney theme={args.theme} {...{ persona: "platform-reader", initialPath: "/platform/services" }} /> };
