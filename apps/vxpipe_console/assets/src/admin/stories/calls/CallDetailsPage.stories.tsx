import { expect, userEvent, within } from "storybook/test";
import type { Meta, StoryObj } from "@storybook/react-vite";

import { CallDetailsStory } from "../../CallDetailsStory";

const meta = {
  title: "Vxpipe/Console/Calls/History",
  component: CallDetailsStory,
  parameters: { layout: "fullscreen" },
  args: { scenario: "ongoing", theme: "dark" },
  argTypes: {
    scenario: {
      control: "select",
      options: [
        "ongoing",
        "ended",
        "keypad-actions",
        "data-request",
        "data-request-live",
        "data-request-rejected",
        "recorded",
        "recorded-exclusions",
        "recorded-incomplete",
        "combined-gaps",
        "recording-unavailable",
        "partial-archive",
        "long-content",
        "metrics",
        "loading",
        "unavailable",
        "malformed-response",
      ],
    },
    theme: { control: "select", options: ["dark", "light"] },
  },
  render: (args) => <CallDetailsStory key={`${args.scenario}-${args.theme}`} {...args} />,
} satisfies Meta<typeof CallDetailsStory>;

export default meta;
type Story = StoryObj<typeof meta>;

export const Ongoing: Story = {};
export const Reconnecting: Story = {
  args: { scenario: "ongoing", reconnecting: true },
  play: async ({ canvasElement }) => {
    await expect(within(canvasElement).getByText(/Reconnecting/)).toBeVisible();
  },
};
export const Ended: Story = { args: { scenario: "ended" } };
export const KeypadActions: Story = { args: { scenario: "keypad-actions" } };
export const KeypadVariables: Story = { args: { scenario: "keypad-actions", initialTab: "variables" } };
export const DataRequestResponse: Story = { args: { scenario: "data-request" } };
export const DataRequestVariables: Story = { args: { scenario: "data-request", initialTab: "variables" } };
export const DataRequestLive: Story = { args: { scenario: "data-request-live" } };
export const LiveActivity: Story = {
  args: { scenario: "data-request-live", replay: true, theme: "light" },
  parameters: { docs: { description: { story: "Simulated observer snapshots over ten seconds. Reload to replay." } } },
  play: async ({ canvasElement }) => {
    const canvas = within(canvasElement);
    await expect(await canvas.findByText(/Your delivery is scheduled/, {}, { timeout: 12000 })).toBeVisible();
  },
};
export const DataRequestRejected: Story = { args: { scenario: "data-request-rejected" } };
export const Recorded: Story = { args: { scenario: "recorded", theme: "light" } };
export const RecordedWithExclusions: Story = {
  args: { scenario: "recorded-exclusions", theme: "light" },
  play: async ({ canvasElement }) => {
    const canvas = within(canvasElement);
    await userEvent.click(canvas.getByRole("button", { name: "Recorded with exclusions" }));
    await expect(canvas.getByRole("dialog")).toHaveTextContent("Recorded with exclusions");
  },
};
export const IncompleteRecording: Story = {
  args: { scenario: "recorded-incomplete", theme: "light" },
  play: async ({ canvasElement }) => {
    const canvas = within(canvasElement);
    await userEvent.click(canvas.getByRole("button", { name: "Incomplete recording" }));
    await expect(canvas.getByRole("dialog")).toHaveTextContent("Incomplete recording");
  },
};
export const PlaybackOnly: Story = { args: { scenario: "recorded", theme: "light", downloadAvailable: false } };
export const PlaybackError: Story = { args: { scenario: "recorded", theme: "light", playbackError: true } };
export const RecordingUnavailable: Story = { args: { scenario: "recording-unavailable" } };
export const PartialArchive: Story = { args: { scenario: "partial-archive" } };
export const CombinedGaps: Story = {
  args: { scenario: "combined-gaps" },
  play: async ({ canvasElement }) => {
    const canvas = within(canvasElement);
    await userEvent.click(canvas.getByRole("button", { name: /Incomplete recording.*Partial history/ }));
    await expect(canvas.getByRole("dialog")).toHaveTextContent("Partial history");
  },
};
export const LongContent: Story = { args: { scenario: "long-content" } };
export const Metrics: Story = {
  args: { scenario: "metrics", initialTab: "metrics", latency: "combined" },
  parameters: { docs: { description: { story: "Twelve synthetic turns and two participant STT sessions. STT stays summarized per participant; LLM, TTS and VAD rows can expand. Each human's VAD row (local Silero) carries end-of-turn detection (EOT) and barge-in stop delay as median, p95 and valid counts; per-turn evidence opens from an expanded measurement." } } },
};
export const Loading: Story = { args: { scenario: "loading" } };
export const Unavailable: Story = { args: { scenario: "unavailable" } };
export const MalformedResponse: Story = { args: { scenario: "malformed-response" } };
export const Narrow: Story = {
  globals: { viewport: { value: "390px-844px", isRotated: false } },
};

export const Latency: Story = {
  args: { scenario: "metrics", initialTab: "metrics", latency: true },
  parameters: { docs: { description: { story: "Synthetic optional latency diagnostics as a VAD row. Fetched when the Metrics tab opens; complete and partial turn evidence remain distinct." } } },
};

export const LatencyLoading: Story = { args: { scenario: "metrics", initialTab: "metrics", latency: "loading" } };
export const LatencyRetry: Story = { args: { scenario: "metrics", initialTab: "metrics", latency: "retry" } };
export const LatencyLarge: Story = { args: { scenario: "metrics", initialTab: "metrics", latency: "large" } };

export const ParticipantSegments: Story = { args: { scenario: "metrics", initialTab: "metrics", latency: "participants" },
  parameters: { docs: { description: { story: "Synthetic participant-owned VAD evidence: two human STT observations, multiple segments per turn, agent-transfer continuity, and explicit missing/omitted evidence." } } } };

export const BargeInLatency: Story = { args: { scenario: "metrics", initialTab: "metrics", latency: "barge-in" },
  parameters: { docs: { description: { story: "Synthetic barge-in stop measurements in the VAD row; available, ambiguous-onset and missing-stop turns remain distinct when expanded." } } } };
