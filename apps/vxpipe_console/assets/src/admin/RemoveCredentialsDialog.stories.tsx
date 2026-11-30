import type { Meta, StoryObj } from "@storybook/react-vite";
import { RemoveCredentialsDialog } from "./RemoveCredentialsDialog";
import { withConnectionTheme } from "./stories/withConnectionTheme";

const meta = {
  title: "Vxpipe/Console/Services/Remove credentials",
  component: RemoveCredentialsDialog,
  decorators: [withConnectionTheme],
  parameters: { layout: "fullscreen" },
  args: { providerName: "MiniMax", bindingName: "narration", onClose: () => {}, onRemove: () => {} },
} satisfies Meta<typeof RemoveCredentialsDialog>;

export default meta;
export const Confirmation: StoryObj<typeof meta> = {};
export const Removing: StoryObj<typeof meta> = { args: { removing: true } };
