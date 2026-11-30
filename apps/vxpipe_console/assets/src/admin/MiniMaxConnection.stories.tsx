import type { Meta, StoryObj } from "@storybook/react-vite";
import { savedConnectionFixture } from "./stories/savedConnectionFixture";
import { ServiceSetupModal } from "./ServiceSetupModal";
import { withConnectionTheme } from "./stories/withConnectionTheme";

const meta = {
  title: "Vxpipe/Console/Services/MiniMax connection",
  component: ServiceSetupModal,
  decorators: [withConnectionTheme],
  args: {
    state: { provider: "minimax", status: "idle" },
    scope: { kind: "platform" },
    onTest: async () => ({ status: "valid" as const }),
    onSubmit: () => {},
    onSelect: () => {},
    onClose: () => {},
  },
} satisfies Meta<typeof ServiceSetupModal>;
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
