import type { Meta, StoryObj } from "@storybook/react-vite";
import { ServiceSetupModal } from "./ServiceSetupModal";
import "./admin.css";

const meta = {
  title: "Vxpipe/Console/Services/MiniMax connection",
  component: ServiceSetupModal,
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
