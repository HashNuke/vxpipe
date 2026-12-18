import { SipCalls } from "./SipCalls";
import { userEvent, within } from "storybook/test";
import type { Meta, StoryObj } from "@storybook/react-vite";
import { SipReview } from "./SipReview";
import "../admin.css";

const meta = {
  title: "Vxpipe/Console/Calls/SIP calls",
  component: SipReview,
  parameters: { layout: "fullscreen" },
} satisfies Meta<typeof SipReview>;
export default meta;
type Story = StoryObj<typeof meta>;

export const Calls: Story = { args: { page: "calls" } };
export const AudioQuality: Story = { args: { page: "calls", metrics: true } };
export const AudioQualityFilters: Story = {
  args: { page: "calls", details: true },
  play: async ({ canvasElement }) => {
    const canvas = within(canvasElement);
    await userEvent.click(await canvas.findByRole("button", { name: "Filters" }));
  },
};

export function CallDirectory() {
  return <SipCalls directory />;
}
