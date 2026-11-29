import type { Meta, StoryObj } from "@storybook/react-vite";
import { ServiceSetupModal } from "./ServiceSetupModal";
import "./admin.css";

const meta = {
  title: "Vxpipe/Console/Services/Soniox connection",
  component: ServiceSetupModal,
  args: {
    state: {provider: "soniox", status: "idle"}, scope: {kind: "platform"},
    onSubmit: () => {}, onSelect: () => {}, onClose: () => {},
    onTest: async () => ({status: "valid" as const}),
  },
} satisfies Meta<typeof ServiceSetupModal>;
export default meta;
export const Connect: StoryObj<typeof meta> = {};
