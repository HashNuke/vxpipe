import type { ComponentProps } from "react";
import type { Meta, StoryObj } from "@storybook/react-vite";
import { savedConnectionFixture } from "../savedConnectionFixture";
import { ServiceSetupModal } from "../../ServiceSetupModal";
import { withConnectionTheme } from "../withConnectionTheme";

const meta = {
  title: "Vxpipe/Console/Platform Integrations/components/MiniMax connection",
  component: ServiceSetupModal,
  decorators: [withConnectionTheme],
  args: {
    theme: "light",
    state: { provider: "minimax", status: "idle" },
    scope: { kind: "platform" },
    onTest: async () => ({ status: "valid" as const }),
    onSubmit: () => {},
    onSelect: () => {},
    onClose: () => {},
  },
} satisfies Meta<ComponentProps<typeof ServiceSetupModal> & { theme: "dark" | "light" }>;
export default meta;
export const Connect: StoryObj<typeof meta> = {};
export const Saved: StoryObj<typeof meta> = {
  args: { connections: [savedConnectionFixture("minimax", { region: "global" })] },
};
export const TestError: StoryObj<typeof ServiceSetupModal> = {
  args: {
    ...Saved.args,
    onTest: async () => ({ status: "error", message: "The credentials were rejected. Check them and try again." }),
  },
};
