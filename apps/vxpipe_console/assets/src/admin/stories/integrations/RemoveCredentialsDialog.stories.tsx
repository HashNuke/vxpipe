import type { ComponentProps } from "react";
import type { Meta, StoryObj } from "@storybook/react-vite";
import { RemoveCredentialsDialog } from "../../RemoveCredentialsDialog";
import { withConnectionTheme } from "../withConnectionTheme";

const meta = {
  title: "Vxpipe/Console/Integrations/components/Remove credentials",
  component: RemoveCredentialsDialog,
  decorators: [withConnectionTheme],
  parameters: { layout: "fullscreen" },
  args: { theme: "light", providerName: "MiniMax", bindingName: "narration", onClose: () => {}, onRemove: () => {} },
} satisfies Meta<ComponentProps<typeof RemoveCredentialsDialog> & { theme: "dark" | "light" }>;

export default meta;
export const Confirmation: StoryObj<typeof meta> = {};
export const Removing: StoryObj<typeof meta> = { args: { removing: true } };
