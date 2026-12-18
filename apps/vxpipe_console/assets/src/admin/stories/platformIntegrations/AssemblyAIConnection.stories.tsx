import type { ComponentProps } from "react";
import type { Meta, StoryObj } from "@storybook/react-vite";
import { savedConnectionFixture } from "../savedConnectionFixture";
import { ServiceSetupModal } from "../../ServiceSetupModal";
import { withConnectionTheme } from "../withConnectionTheme";

const meta = {
  title: "Vxpipe/Console/Platform Integrations/components/AssemblyAI connection",
  component: ServiceSetupModal,
  decorators: [withConnectionTheme],
  args: {
    theme: "light",
    state: {provider: "assemblyai", status: "idle"}, scope: {kind: "platform"},
    onSubmit: () => {}, onSelect: () => {}, onClose: () => {},

  },
} satisfies Meta<ComponentProps<typeof ServiceSetupModal> & { theme: "dark" | "light" }>;
export default meta;
export const Connect: StoryObj<typeof meta> = {};
export const Saved: StoryObj<typeof meta> = {
  args: { connections: [savedConnectionFixture("assemblyai", { region: "eu" })] },
};
