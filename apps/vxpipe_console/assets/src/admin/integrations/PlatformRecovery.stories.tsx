import type { Meta, StoryObj } from "@storybook/react-vite";
import { DirectoryRecoveryPreview } from "./DirectoryRecoveryStory";

const meta = { title: "Vxpipe/Console/Platform Integrations/Directory recovery", component: DirectoryRecoveryPreview,
  args: { theme: "dark" }, argTypes: { theme: { control: "select", options: ["dark", "light"] } },
  parameters: { layout: "fullscreen", docs: { description: { component: "Production cursor recovery with local fixture responses; no directory HTTP requests." } } },
} satisfies Meta<typeof DirectoryRecoveryPreview>;
export default meta;
type Story = StoryObj<typeof meta>;

export const InvalidPage: Story = {};
