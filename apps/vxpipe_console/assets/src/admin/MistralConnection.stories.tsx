import type { Meta, StoryObj } from "@storybook/react-vite";
import { savedConnectionFixture } from "./stories/savedConnectionFixture";
import { ServiceSetupModal } from "./ServiceSetupModal";
import { StoryWorkspace } from "./stories/StoryWorkspace";
import type { CredentialTestResult } from "./serviceTypes";

const meta = {
  title: "Vxpipe/Console/Services/Mistral connection",
  component: ServiceSetupModal,
  parameters: { layout: "fullscreen" },
  render: args => <StoryWorkspace path="/platform/services" theme="light"><ServiceSetupModal {...args} /></StoryWorkspace>,
  args: {
    state: { provider: "mistral", status: "idle" },
    scope: { kind: "platform" },
    onSubmit: () => {}, onSelect: () => {}, onClose: () => {},
    onTest: async (): Promise<CredentialTestResult> => ({ status: "valid" }),
  },
} satisfies Meta<typeof ServiceSetupModal>;
export default meta;
export const Connect: StoryObj<typeof meta> = {};
export const ReplaceKey: StoryObj<typeof meta> = {
  args: { connections: [savedConnectionFixture("mistral")] },
};
