import type { Meta, StoryObj } from "@storybook/react-vite";
import { savedConnectionFixture } from "./stories/savedConnectionFixture";
import { ServiceSetupModal } from "./ServiceSetupModal";
import { withConnectionTheme } from "./stories/withConnectionTheme";

const meta = {
  title: "Vxpipe/Console/Services/AssemblyAI connection",
  component: ServiceSetupModal,
  decorators: [withConnectionTheme],
  args: {
    state: {provider: "assemblyai", status: "idle"}, scope: {kind: "platform"},
    onSubmit: () => {}, onSelect: () => {}, onClose: () => {},

  },
} satisfies Meta<typeof ServiceSetupModal>;
export default meta;
export const Connect: StoryObj<typeof meta> = {};
export const Saved: StoryObj<typeof meta> = {
  args: { connections: [savedConnectionFixture("assemblyai", { region: "eu" })] },
};
