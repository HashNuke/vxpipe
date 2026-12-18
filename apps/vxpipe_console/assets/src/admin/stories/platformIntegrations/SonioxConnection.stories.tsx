import type { ComponentProps } from "react";
import type { Meta, StoryObj } from "@storybook/react-vite";
import { savedConnectionFixture } from "../savedConnectionFixture";
import { ServiceSetupModal } from "../../ServiceSetupModal";
import { withConnectionTheme } from "../withConnectionTheme";

const meta = {
  title: "Vxpipe/Console/Platform Integrations/components/Soniox connection",
  component: ServiceSetupModal,
  decorators: [withConnectionTheme],
  args: {
    theme: "light",
    state: {provider: "soniox", status: "idle"}, scope: {kind: "platform"},
    onSubmit: () => {}, onSelect: () => {}, onClose: () => {},
    onTest: async () => ({status: "valid" as const}),
  },
} satisfies Meta<ComponentProps<typeof ServiceSetupModal> & { theme: "dark" | "light" }>;
export default meta;
export const Connect: StoryObj<typeof meta> = {};
export const Saved: StoryObj<typeof meta> = {
  args: { connections: [savedConnectionFixture("soniox", { region: "eu" })] },
};
