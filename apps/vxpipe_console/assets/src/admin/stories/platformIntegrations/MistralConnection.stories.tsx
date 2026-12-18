import type { ComponentProps } from "react";
import type { Meta, StoryObj } from "@storybook/react-vite";
import { savedConnectionFixture } from "../savedConnectionFixture";
import { ServiceSetupModal } from "../../ServiceSetupModal";
import { StoryWorkspace } from "../StoryWorkspace";
import type { CredentialTestResult } from "../../serviceTypes";

const meta = {
  title: "Vxpipe/Console/Platform Integrations/components/Mistral connection",
  component: ServiceSetupModal,
  parameters: { layout: "fullscreen" },
  render: ({ theme, ...args }) => <StoryWorkspace path="/platform/services" theme={theme}><ServiceSetupModal {...args} /></StoryWorkspace>,
  args: {
    theme: "light",
    state: { provider: "mistral", status: "idle" },
    scope: { kind: "platform" },
    onSubmit: () => {}, onSelect: () => {}, onClose: () => {},
    onTest: async (): Promise<CredentialTestResult> => ({ status: "valid" }),
  },
} satisfies Meta<ComponentProps<typeof ServiceSetupModal> & { theme: "dark" | "light" }>;
export default meta;
export const Connect: StoryObj<typeof meta> = {};
export const ReplaceKey: StoryObj<typeof meta> = {
  args: { connections: [savedConnectionFixture("mistral")] },
};
