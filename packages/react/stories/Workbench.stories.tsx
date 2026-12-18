import type { Meta, StoryObj } from "@storybook/react-vite";
import { Workbench } from "./Workbench.js";

const meta = {
  title: "Vxpipe/React/Workbench",
  component: Workbench,
  decorators: [
    (Story, { args }) => (
      <div style={{ minHeight: "100dvh", background: args.theme === "dark" ? "oklch(0.21 0.006 285.885)" : "white" }}>
        <Story />
      </div>
    ),
  ],
  parameters: {
    layout: "fullscreen",
    docs: {
      description: {
        component:
          "Production CallConsole with synthetic data. No network calls, audio playback or microphone capture. Change scenarios, themes and fixture timing through Storybook Controls.",
      },
    },
  },
  args: {
    theme: "dark",
    scenario: "conversation",
    startScenario: "conversation",
    animateSpeech: false,
    attached: true,
    initialTab: "chat",
  },
  render: (args) => (
    <Workbench
      key={`${args.theme}-${args.scenario}-${args.startScenario}-${args.initialTab}`}
      {...args}
    />
  ),
  argTypes: {
    theme: { control: "select", options: ["light", "dark"] },
    scenario: {
      control: "select",
      options: [
        "ready",
        "conversation",
        "technical-events",
        "listening-cues",
        "handoff",
        "human-handoff",
        "phone-caller",
        "tool-states",
        "microphone-denied",
        "microphone-denied-ready",
        "no-alignment",
        "ended",
        "failed",
      ],
    },
    startScenario: { control: "select", options: ["conversation", "handoff", "human-handoff"] },
    initialTab: {
      control: "select",
      options: ["chat", "variables", "metrics", "participants"],
    },
    animateSpeech: {
      control: "boolean",
      description: "Animate fixture word timing without playing audio.",
    },
    attached: {
      control: "boolean",
      description: "Attach the synthetic live RTVI and device controller.",
    },
  },
} satisfies Meta<typeof Workbench>;
export default meta;
type Story = StoryObj<typeof meta>;
export const Conversation: Story = {};
export const TechnicalEvents: Story = { args: { scenario: "technical-events" } };
export const ListeningCues: Story = { args: { scenario: "listening-cues" } };
export const ReadyToStart: Story = { args: { scenario: "ready" } };
export const AgentHandoff: Story = { args: { scenario: "handoff" } };
export const HumanHandoff: Story = { args: { scenario: "human-handoff" } };
export const PhoneCaller: Story = { args: { scenario: "phone-caller" } };
export const ToolCallStates: Story = { args: { scenario: "tool-states" } };
export const Variables: Story = { args: { initialTab: "variables" } };
export const Metrics: Story = { args: { initialTab: "metrics" } };
export const Participants: Story = { args: { initialTab: "participants" } };
export const MicrophoneDenied: Story = {
  args: { scenario: "microphone-denied" },
};
export const MicrophoneDeniedBeforeCall: Story = {
  args: { scenario: "microphone-denied-ready" },
};
export const NoWordTiming: Story = { args: { scenario: "no-alignment" } };
export const Ended: Story = { args: { scenario: "ended" } };
export const RemoteEnded: Story = {
  args: { scenario: "ended", attached: false },
};
export const RemoteOngoing: Story = {
  args: { scenario: "conversation", attached: false },
};
export const ConnectionFailed: Story = { args: { scenario: "failed" } };
export const Light: Story = { args: { theme: "light" } };

export const Latency: Story = { args: { initialTab: "metrics", latency: "available" } };
export const LatencyLoading: Story = { args: { initialTab: "metrics", latency: "loading" } };
export const LatencyRetry: Story = { args: { initialTab: "metrics", latency: "retry" } };
export const LatencyLarge: Story = { args: { initialTab: "metrics", latency: "large" } };

export const ParticipantSegments: Story = { args: { initialTab: "metrics", latency: "participants" },
  parameters: { docs: { description: { story: "Synthetic participant-owned VAD evidence: caller input stays continuous across a response-agent transfer; a second human uses operational Silero with a reset gap." } } } };
