import { useState } from "react";
import { RingDurationField } from "./phone-routing";
import { withStoryVoiceCatalog } from "./withStoryVoiceCatalog";
import { storyPhoneNumbers, storyTelnyx } from "./phone-number-fixtures";
import { useInspectorFixture } from "./useInspectorFixture";
import { Inspector } from "./inspector";
import type { Meta, StoryObj } from "@storybook/react-vite";
import { expect, within } from "storybook/test";
import { EditorTheme } from "./EditorTheme";
import type { HumanInspectorTab } from "./human-inspector-tabs";
import { editorStoryFixture as editorFixture } from "./editorFixtures";
import type { SourceDocument } from "./types";
import "../admin.css";

type Props = { ringMs?: number; theme: "light" | "dark"; initial: SourceDocument; initialTab?: HumanInspectorTab };
function HumanInspectorStory({ ringMs, theme, initial, initialTab = "connection" }: Props) {
  const [value, setValue] = useState<number | undefined>(ringMs);
  const props = useInspectorFixture(initial, "specialist", initialTab);
  const human = props.document.source.participants.specialist;
  const dialing = human?.type === "human" && human.connection.mode === "dial" && human.connection.service !== "web";
  if (dialing && value !== undefined && (value < 5000 || value > 60000 || value % 1000 !== 0)) {
    props.issues = [...props.issues, { code: "invalid_flow", path: ["participants", "specialist", "connection", "ring_timeout_ms"], reason: "Enter a whole number from 5 to 60 seconds." }];
  }
  return <EditorTheme theme={theme}><main className="min-h-screen bg-muted p-0 sm:p-6"><div className="mx-auto h-dvh min-h-[32rem] w-full max-w-[34rem] overflow-hidden border border-border bg-background sm:h-[calc(100dvh-3rem)] sm:rounded-md">
    <Inspector {...props} {...(dialing && ringMs !== undefined && { ringField:
      <RingDurationField participantKey="specialist" value={value} readOnly={initial.readOnly} onChange={setValue} /> })} lookups={{ phoneNumbers: storyPhoneNumbers, telephonyServices: [storyTelnyx, { key: "twilio", name: "Twilio", provider: "twilio" }], credentialNames: { deepgram: ["production"] }, mcpIntegrations: [] }} />
  </div></main></EditorTheme>;
}
const phone = structuredClone(editorFixture);
phone.source.participants.specialist = { type: "human", description: "Appointment specialist", connection: { service: "telnyx", mode: "dial", admission: "transfer", number: "+15550001000", caller_id: { type: "number", number: "+15550003000" } }, transfer_notice: "Please help this caller with their appointment." };
const variable = structuredClone(phone);
variable.source.call_variables = { sections: { routing: { schema: { type: "object", properties: { support_phone: { type: "string" } } } } } };
variable.source.participants.specialist = { ...phone.source.participants.specialist, connection: { service: "telnyx", mode: "dial", number_from_variable: { section: "routing", variable: "support_phone" }, caller_id: { type: "number", number: "+15550003000" } } };
variable.source.participants.intake = { type: "agent", prompt: "Help the caller.", transfers: ["specialist"], variable_permissions: { routing: ["read"] } };
const overrides = structuredClone(phone);
overrides.source.defaults = { model_type: "llm", capabilities: {
  model_inference: { provider: "fixture", model: "test" },
  text_to_speech: { provider: "morse", model: "morse" },
  speech_to_text: { provider: "deepgram", model: "flux-general-multi", options: { encoding: "linear16", sample_rate: 48000 } },
} };
overrides.source.participants.specialist!.capabilities = { speech_to_text: { provider: "deepgram", model: "flux-general-multi" } };
overrides.source.participants.specialist!.while_present = { record_audio: false, transcript_routes: { caller: ["specialist"] } };

const meta = {
  decorators: [withStoryVoiceCatalog],
  title: "Vxpipe/Console/Flow Editor/components/Human inspectors",
  component: HumanInspectorStory,
  parameters: { layout: "fullscreen" },
  args: { theme: "dark", initial: phone },
  argTypes: { theme: { control: "select", options: ["dark", "light"] } },
} satisfies Meta<typeof HumanInspectorStory>;
export default meta;
type Story = StoryObj<typeof meta>;
export const HumanInspectorDefault: Story = { play: async ({ canvasElement }) => {
  const canvas = within(canvasElement);
  await expect(canvas.findByLabelText("Agent name")).resolves.toHaveValue("specialist");
  await expect(canvas.findByLabelText("Phone number to dial")).resolves.toHaveValue("+15550001000");
  await expect(canvas.findByLabelText("Private briefing")).resolves.toBeInTheDocument();
  await expect(canvas.findByRole("button", { name: "About private briefing" })).resolves.toBeVisible();
  await expect(canvas.findByText("Automatically added at the end: “Please press 1 to connect the call”.")).resolves.toBeVisible();
  await expect(canvas.findByRole("combobox", { name: "Transfer connection" })).resolves.toHaveTextContent("+15550003000");
} };
export const WebDestination: Story = { args: { initial: editorFixture }, play: async ({ canvasElement }) => {
  const canvas = within(canvasElement);
  await expect(canvas.findByLabelText("Private briefing")).resolves.toBeInTheDocument();
  await expect(canvas.findByRole("button", { name: "About private briefing" })).resolves.toBeVisible();
  await expect(canvas.getByRole("combobox", { name: "Transfer connection" })).toHaveTextContent("WebRTC");
  expect(canvas.queryByText(/Automatically added at the end/)).toBeNull();
} };
const inboundPhone = structuredClone(editorFixture);
inboundPhone.source.participants.caller = {type: "human", connection: {service: "telnyx", mode: "receive", admission: "start_call", number: "+15550001000"}};
export const IncomingNumberCallerId: Story = {args: {initial: inboundPhone}};
export const VariableDestination: Story = { args: { initial: variable } };
export const VoiceAndModel: Story = { name: "Models", args: { initial: overrides, initialTab: "voice" } };
export const Presence: Story = { name: "Media", args: { initial: overrides, initialTab: "presence" } };
export const ReadOnly: Story = { args: { initial: { ...phone, readOnly: true } } };

function briefing(text: string): Story {
  const initial = structuredClone(editorFixture);
  const human = initial.source.participants.specialist!;
  if (human.type === "human") human.transfer_notice = text || undefined;
  return { args: { initial } };
}
export const BriefingEmpty = briefing("");
export const BriefingWithMentions = briefing('Confirm the appointment for {{ appointment.date | default: "an unknown date" }}.');
export const BriefingWithIssue = briefing("Confirm the appointment for {{ appointment.missing }}.");

const nonTransfer = structuredClone(editorFixture);
nonTransfer.source.participants.specialist = { type: "human", connection: { service: "web", mode: "receive", admission: "start_call" } };
export const NonTransferHuman: Story = { args: { initial: nonTransfer }, play: async ({ canvasElement }) => {
  const canvas = within(canvasElement);
  await expect(canvas.findByLabelText("Agent name")).resolves.toHaveValue("specialist");
  expect(canvas.queryByLabelText("Private briefing")).toBeNull();
  expect(canvas.queryByRole("button", { name: "About private briefing" })).toBeNull();
  expect(canvas.queryByText(/Automatically added at the end/)).toBeNull();
} };

const librarian = structuredClone(phone);
librarian.source.participants.specialist!.name = "Librarian";
if (librarian.source.participants.specialist?.type === "human") librarian.source.participants.specialist.transfer_notice = "The caller needs help with a library request.";
export const StaffRinging: Story = {
  args: { initial: librarian, ringMs: 20000, theme: "light" },
  play: async ({ canvasElement }) => {
    const canvas = within(canvasElement);
    await expect(canvas.getByRole("spinbutton", { name: "Ring for" })).toHaveValue(20);
    await expect(canvas.queryByText("If unanswered")).toBeNull();
  },
};
export const InvalidRingTime: Story = {
  args: { initial: librarian, ringMs: 65000, theme: "light" },
  play: async ({ canvasElement }) => {
    await expect(within(canvasElement).findByText(/whole number/)).resolves.toBeVisible();
  },
};
