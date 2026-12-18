import type { Meta, StoryObj } from "@storybook/react-vite";
import { DirectoryRecoveryPreview } from "./DirectoryRecoveryStory";

const meta = { title: "Vxpipe/Console/Integrations/Directory recovery", component: DirectoryRecoveryPreview,
  args: { theme: "dark" }, argTypes: { theme: { control: "select", options: ["dark", "light"] } },
  parameters: { layout: "fullscreen", docs: { description: { component: "Tenant directory outages and missing logos with local fixture responses." } } },
} satisfies Meta<typeof DirectoryRecoveryPreview>;
export default meta;
type Story = StoryObj<typeof meta>;

// Browsers block this local unsafe port before network I/O.
export const BrokenLogo: Story = { args: { brokenLogo: true } };

export const DirectoryUnavailable: Story = { args: { outage: true } };
