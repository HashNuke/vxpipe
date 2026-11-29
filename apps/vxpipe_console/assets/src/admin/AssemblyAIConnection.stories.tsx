import type { Meta, StoryObj } from "@storybook/react-vite";
import { ServiceSetupModal } from "./ServiceSetupModal";
import "./admin.css";

const meta = {
  title: "Vxpipe/Console/Services/AssemblyAI connection",
  component: ServiceSetupModal,
  args: {
    state: {provider: "assemblyai", status: "idle"}, scope: {kind: "platform"},
    onSubmit: () => {}, onSelect: () => {}, onClose: () => {},

  },
} satisfies Meta<typeof ServiceSetupModal>;
export default meta;
export const Connect: StoryObj<typeof meta> = {};
