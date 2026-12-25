import { withStoryVoiceCatalog } from "./withStoryVoiceCatalog";
import { emptyStoryPhoneNumbers, occupiedStoryPhoneNumbers, storyPhoneNumbers, storyTelnyx, storyTwilio } from "./phone-number-fixtures";
import type { PhoneNumberLoader } from "./inspectorTypes";
import { useState } from "react";
import type { Meta, StoryObj } from "@storybook/react-vite";
import { expect, userEvent, waitFor, within } from "storybook/test";
import { EditorTheme } from "./EditorTheme";
import { FlowLevelInspector, type CallSettingsTab } from "./flow-level-inspector";
import { editorStoryFixture as editorFixture } from "./editorFixtures";
import { modelCatalogFixture } from "../modelCatalogFixtures";
import { validateSource } from "./validation";
import type { SourceDocument } from "./types";
import "../admin.css";

const variables: SourceDocument = { ...editorFixture, flowDefinition: { ...editorFixture.flowDefinition,
  call_variables: { sections: { contact: { schema: { type: "object", additionalProperties: false, required: ["phone"], properties: {
    phone: { type: "string", minLength: 3 },
    preferences: { type: "array", items: { type: "object", additionalProperties: false, properties: { channel: { type: "string", enum: ["phone", "email"] }, enabled: { type: "boolean" } } } },
  } } } } },
  participants: { ...editorFixture.flowDefinition.participants, intake: { type: "agent", prompt: "Collect the caller's contact details.", variable_permissions: { contact: ["read"] } },
    reviewer: { type: "agent", prompt: "Review the caller's request.", variable_permissions: { contact: ["read"] } },
  },
} };
const incoming = structuredClone(editorFixture);
incoming.flowDefinition.defaults = { model_type: "llm", capabilities: {
  model_inference: { provider: "fixture", model: "test" },
  text_to_speech: { provider: "deepgram", model: "flux", options: { voice: "hannah" } },
  speech_to_text: { provider: "morse", model: "morse" },
} };
incoming.flowDefinition.participants.__entry__ = { type: "entry", opening: { type: "text", text: "Welcome to reception. This call may be recorded to help us improve our service." } };
const outgoing = structuredClone(incoming);
delete outgoing.flowDefinition.incoming_call;
outgoing.flowDefinition.outgoing_call = { callee: "caller", handled_by: "intake", ring_timeout_ms: 30000 };
outgoing.flowDefinition.participants.caller = { type: "human", name: "Callee", connection: { service: "telnyx", mode: "dial" } };
outgoing.flowDefinition.participants.__entry__ = { type: "entry", opening: { type: "file_url", url: "https://example.test/welcome.wav" } };

type Props = { theme: "dark" | "light"; initial?: SourceDocument; initialTab?: CallSettingsTab; noPhoneServices?: boolean; phoneNumbers?: PhoneNumberLoader };
function CallSettingsStory({ theme, initial = editorFixture, initialTab = "connection", noPhoneServices = false, phoneNumbers = storyPhoneNumbers }: Props) {
  const [document, onChange] = useState(initial);
  const [tab, onTabChange] = useState(initialTab);
  return <EditorTheme theme={theme}><main className="min-h-screen bg-muted p-0 sm:p-6"><div className="mx-auto h-dvh min-h-[32rem] w-full max-w-[34rem] overflow-hidden border border-border sm:h-[calc(100dvh-3rem)] sm:rounded-md">
    <FlowLevelInspector document={document} onChange={onChange} issues={validateSource(document.flowDefinition)} catalog={modelCatalogFixture}
      lookups={{ phoneNumbers, telephonyServices: noPhoneServices ? [] : initial.flowDefinition.outgoing_call ? [storyTelnyx, storyTwilio] : [storyTelnyx] }}
      tab={tab} onTabChange={onTabChange} />
  </div></main></EditorTheme>;
}
const meta = { decorators: [withStoryVoiceCatalog], title: "Vxpipe/Console/Flow Editor/components/Call settings inspector", component: CallSettingsStory, parameters: { layout: "fullscreen" }, args: { theme: "dark" }, argTypes: { theme: { control: "select", options: ["dark", "light"] } } } satisfies Meta<typeof CallSettingsStory>;
export default meta;
type Story = StoryObj<typeof meta>;
export const Default: Story = {};
export const Variables: Story = { args: { initialTab: "variables" }, play: async ({ canvasElement }) => {
  const canvas = within(canvasElement);
  await userEvent.click(canvas.getByRole("button", { name: "Add section" }));
  const dialog = within(within(canvasElement.ownerDocument.body).getByRole("dialog", { name: "Add section" }));
  await userEvent.type(dialog.getByRole("textbox", { name: "Section name" }), "contact");
  await userEvent.click(dialog.getByRole("button", { name: "Add section" }));
  await expect(canvas.getByRole("heading", { name: "contact" })).toBeVisible();
} };
export const NestedVariables: Story = { args: { initial: variables, initialTab: "variables" } };
export const ReadOnlyVariables: Story = { args: { initial: { ...variables, readOnly: true }, initialTab: "variables" } };
export const Defaults: Story = { args: { initialTab: "defaults" } };
export const Media: Story = { args: { initialTab: "media" }, play: async ({ canvasElement }) => {
  const canvas = within(canvasElement);
  await expect(canvas.getByRole("combobox", { name: "Record audio" })).toBeVisible();
  await expect(canvas.getByRole("region", { name: "Wait sounds" })).toBeVisible();
  await expect(canvas.getByRole("combobox", { name: "Call setup" })).toBeVisible();
} };
export const Advanced: Story = { args: { initialTab: "advanced", initial: { ...editorFixture, flowDefinition: { ...editorFixture.flowDefinition, transfer_policy: { attempt_timeout_ms: 900 } } } } };

export const IncomingConnection: Story = { args: { initial: incoming }, play: async ({ canvasElement }) => {
  const canvas = within(canvasElement);
  await expect(canvas.getByRole("heading", { name: "Call settings" })).toBeVisible();
  await expect(canvas.getByRole("tab", { name: "Connection" })).toHaveAttribute("aria-selected", "true");
  await expect(canvas.getByRole("textbox", { name: "Caller name" })).toBeVisible();
  await expect(canvas.findByRole("combobox", { name: "Incoming connection" })).resolves.toHaveTextContent("WebRTC");
  await expect(canvas.findByRole("combobox", { name: "Opening" })).resolves.toHaveTextContent("Text");
} };
export const OutgoingConnection: Story = { args: { initial: outgoing }, play: async ({ canvasElement }) => {
  const canvas = within(canvasElement);
  await expect(canvas.getByText("Outgoing call")).toBeVisible();
  await expect(canvas.getByRole("textbox", { name: "Callee name" })).toHaveValue("Callee");
  await expect(canvas.getByRole("tab", { name: "Connection" })).toHaveAttribute("aria-selected", "true");
  await expect(canvas.getByRole("spinbutton", { name: "Ring timeout (seconds)" })).toHaveValue(30);
  await expect(canvas.getByRole("textbox", { name: "Audio file URL" })).toHaveValue("https://example.test/welcome.wav");
  const body = within(canvasElement.ownerDocument.body);
  const picker = canvas.getByRole("combobox", { name: "Outgoing connection" });
  await expect(picker).toHaveTextContent("Telnyx");
  await userEvent.click(picker);
  await waitFor(() => expect(body.getByRole("option", { name: /Twilio/ })).toBeVisible());
  await expect(body.queryByRole("option", { name: /WebRTC|Asterisk/ })).toBeNull();
  await userEvent.keyboard("{Escape}");
  await waitFor(() => expect(picker).toHaveAttribute("aria-expanded", "false"));
  await expect(canvas.getByRole("combobox", { name: "Number source" })).toHaveTextContent("Outgoing request (to)");
} };
export const InvalidRingTimeout: Story = { args: { initial: { ...outgoing, flowDefinition: { ...outgoing.flowDefinition, outgoing_call: { callee: "caller", handled_by: "intake", ring_timeout_ms: 4999 } } } } };

async function chooseTelnyx(body: ReturnType<typeof within>) {
  await userEvent.click(body.getByRole("combobox", { name: "Incoming connection" }));
  await userEvent.click(await body.findByRole("option", { name: /Telnyx/ }));
}

export const ChoosePhoneNumber: Story = { args: { initial: editorFixture }, play: async ({ canvasElement }) => {
  const body = within(canvasElement.ownerDocument.body);
  await chooseTelnyx(body);
  await expect(body.findByRole("dialog", { name: "Telnyx phone connection" })).resolves.toBeVisible();
  await expect(body.findByRole("radio", { name: /Support/ })).resolves.toBeDisabled();
} };
export const NoPhoneServices: Story = { args: { initial: editorFixture, noPhoneServices: true }, play: async ({ canvasElement }) => {
  const body = within(canvasElement.ownerDocument.body);
  await userEvent.click(body.getByRole("combobox", { name: "Incoming connection" }));
  for (const name of [/Telnyx/, /Twilio/]) {
    await expect(body.findByRole("option", { name })).resolves.toHaveAttribute("aria-disabled", "true");
  }
} };

export const NoPhoneNumbers: Story = { args: { initial: editorFixture, phoneNumbers: emptyStoryPhoneNumbers }, play: async ({ canvasElement }) => {
  const body = within(canvasElement.ownerDocument.body);
  await chooseTelnyx(body);
  await expect(body.findByText("Please buy a phone number on the telephony platform.")).resolves.toBeVisible();
} };
export const AllPhoneNumbersInUse: Story = { args: { initial: editorFixture, phoneNumbers: occupiedStoryPhoneNumbers }, play: async ({ canvasElement }) => {
  const body = within(canvasElement.ownerDocument.body);
  await chooseTelnyx(body);
  await expect(body.findByText("No phone numbers available for use. Please buy a phone number on the telephony platform")).resolves.toBeVisible();
} };

const fileOpening = { type: "file_url" as const, url: "https://example.test/welcome.wav" };
const speechDefaults = { model_type: "speech_to_speech" as const, capabilities: {
  speech_to_speech: { provider: "google", model: "gemini-live" },
  text_to_speech: { provider: "morse", model: "morse" },
  speech_to_text: { provider: "morse", model: "morse" },
} };
const speechOpening: SourceDocument = { ...editorFixture, flowDefinition: { ...editorFixture.flowDefinition, defaults: speechDefaults, participants: { ...editorFixture.flowDefinition.participants, __entry__: { type: "entry", opening: fileOpening } } } };
export const SpeechToSpeechFileOpening: Story = {
  args: { initialTab: "connection", initial: speechOpening },
  play: async ({ canvasElement }) => {
    const canvas = within(canvasElement);
    await expect(canvas.getByLabelText("Audio file URL")).toHaveValue(fileOpening.url);
    await expect(canvas.getByRole("combobox", { name: "Opening" })).toHaveTextContent("Audio file URL");
  },
};
export const SpokenEntryOpeningWithStsDefaults: Story = {
  args: { initialTab: "connection", initial: { ...speechOpening, flowDefinition: { ...speechOpening.flowDefinition, participants: { ...speechOpening.flowDefinition.participants, __entry__: { type: "entry", opening: { type: "text", text: "Welcome to reception." } } } } } },
  play: async ({ canvasElement }) => {
    const canvas = within(canvasElement);
    await expect(canvas.getByLabelText("Opening message")).toHaveValue("Welcome to reception.");
    await expect(canvas.queryByRole("button", { name: "Call settings → Models" })).not.toBeInTheDocument();
  },
};
export const EntryOpeningWithoutVoice: Story = {
  args: { initialTab: "connection", initial: { ...editorFixture, flowDefinition: { ...editorFixture.flowDefinition, defaults: { model_type: "llm" as const, capabilities: { model_inference: { provider: "fixture", model: "test" } } }, participants: { ...editorFixture.flowDefinition.participants, __entry__: { type: "entry", opening: { type: "text", text: "Welcome." } } } } } },
};

export const BooleanVariableEnum: Story = {
  args: { initial: variables, initialTab: "variables" },
  play: async ({ canvasElement }) => {
    const body = within(canvasElement.ownerDocument.body);
    await userEvent.click(body.getByRole("button", { name: "Edit contact / phone" }));
    await userEvent.click(body.getByRole("combobox", { name: "contact / phone type" }));
    await userEvent.click(body.getByRole("option", { name: "boolean" }));
    await expect(body.findByRole("checkbox", { name: "contact / phone enum" })).resolves.toBeDisabled();
  },
};

const entryMenu = structuredClone(incoming);
entryMenu.flowDefinition.schema_version = "20261128.01";
entryMenu.flowDefinition.participants.__entry__ = {
  type: "entry", keypad_actions: { caller: {
    "1": { type: "transfer", participant: "intake" },
    "2": { type: "transfer", participant: "specialist" },
  } }, on_no_key: "handoff",
};
entryMenu.flowDefinition.media_policy = { record_audio: true };
export const EntryKeypadMenu: Story = { args: { initial: entryMenu, initialTab: "connection" } };
export const RecordDuringEntry: Story = { args: { initial: entryMenu, initialTab: "media" } };
