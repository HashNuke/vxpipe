import { libraryPhones } from "./library-phones-fixture";
import { withStoryVoiceCatalog } from "./withStoryVoiceCatalog";
import { useState } from "react";
import type { Meta, StoryObj } from "@storybook/react-vite";
import { expect, within } from "storybook/test";
import { EditorTheme } from "./EditorTheme";
import { InspectorShell } from "./inspector-primitives";
import { EntryHandlerField } from "./entry-handler-field";
import { MediaPolicyFields } from "./media-policy-fields";
import { WaitSoundsPanel } from "./wait-sounds-panel";
import { AdvancedPanel } from "./advanced-panel";
import { DefaultsPanel } from "./defaults-panel";
import { modelCatalogFixture } from "../modelCatalogFixtures";
import type { ModelCatalog } from "../modelCatalog";
import { editorStoryFixture as editorFixture } from "./editorFixtures";
import { validateSource } from "./validation";
import type { SourceDocument } from "./types";
import "../admin.css";

type Props = { backup?: string; panel: "direction" | "media" | "wait" | "advanced" | "defaults"; theme: "light" | "dark"; initial?: SourceDocument; catalog?: ModelCatalog };
const titles = { direction: "Handled by", media: "Media", wait: "Wait sounds", advanced: "Advanced", defaults: "Default capabilities" };
function SettingsPanelStory({ backup, panel, theme, initial = editorFixture, catalog = modelCatalogFixture }: Props) {
  const [document, onChange] = useState(() => backup === undefined ? initial : { ...libraryPhones(backup), readOnly: initial.readOnly });
  const props = { document, onChange, issues: validateSource(document.flowDefinition) };
  return <EditorTheme theme={theme}><main className="min-h-screen bg-muted p-0 sm:p-6"><div className="mx-auto h-dvh min-h-[32rem] w-full sm:h-[calc(100dvh-3rem)] max-w-[34rem] overflow-hidden border border-border bg-background sm:rounded-md">
    <InspectorShell title="Call settings" subtitle={titles[panel]}>
      {panel === "direction" ? <EntryHandlerField {...props} />
        : panel === "defaults" ? <DefaultsPanel {...props} catalog={catalog} />
        : panel === "media" ? <MediaPolicyFields {...props} participantKey={null} />
        : panel === "wait" ? <WaitSoundsPanel {...props} /> : <AdvancedPanel {...props} />}
    </InspectorShell>
  </div></main></EditorTheme>;
}
const meta = {
  decorators: [withStoryVoiceCatalog],
  title: "Vxpipe/Console/Flow Editor/components/Call settings panels",
  component: SettingsPanelStory,
  parameters: { layout: "fullscreen" },
  args: { theme: "dark", panel: "direction" },
  argTypes: { theme: { control: "select", options: ["dark", "light"] } },
} satisfies Meta<typeof SettingsPanelStory>;
export default meta;
type Story = StoryObj<typeof meta>;
export const EntryHandler: Story = {
  play: async ({ canvasElement }) => {
    const canvas = within(canvasElement);
    await expect(canvas.getByRole("combobox", { name: "Handled by" })).toBeVisible();
    await expect(canvas.queryByRole("button", { name: /Switch to/ })).not.toBeInTheDocument();
    canvasElement.dataset.editorStoryReady = "true";
  },
};
export const MediaAndRecording: Story = { args: { panel: "media", initial: { ...editorFixture, flowDefinition: { ...editorFixture.flowDefinition, media_policy: { audio_routes: { intake: ["caller"], caller: ["intake"] }, record_audio: false } } } } };
export const MediaRecordingOn: Story = { args: { panel: "media", initial: { ...editorFixture, flowDefinition: { ...editorFixture.flowDefinition, media_policy: { audio_routes: { intake: ["caller"], caller: ["intake"] }, record_audio: true } } } } };
export const WaitSounds: Story = { args: { panel: "wait", initial: { ...libraryPhones("second"), flowDefinition: { ...libraryPhones("second").flowDefinition, wait_sounds: { transfer_to_agent: "https://example.test/wait.wav", transfer_joining: null } } } } };
export const AllSilent: Story = { args: { panel: "wait", initial: { ...libraryPhones("second"), flowDefinition: { ...libraryPhones("second").flowDefinition, wait_sounds: null } } } };
export const Advanced: Story = { args: { panel: "advanced", initial: { ...editorFixture, flowDefinition: { ...editorFixture.flowDefinition, transfer_policy: { attempt_timeout_ms: 900 } } } } };
export const HistoricalReadOnly: Story = { args: { panel: "advanced", initial: { ...editorFixture, readOnly: true } } };
export const DefaultModels: Story = { args: { panel: "defaults", initial: { ...editorFixture, flowDefinition: { ...editorFixture.flowDefinition, defaults: { model_type: "llm", capabilities: {
  model_inference: { provider: "google", model: "gemini-2.5-flash" },
  text_to_speech: { provider: "morse", model: "morse" },
  speech_to_text: { provider: "morse", model: "morse" },
} } } } } };
export const BothFamiliesPreserved: Story = { args: { panel: "defaults", initial: { ...editorFixture, flowDefinition: { ...editorFixture.flowDefinition, defaults: { model_type: "speech_to_speech", capabilities: {
  model_inference: { provider: "google", model: "gemini-2.5-flash" },
  text_to_speech: { provider: "deepgram", model: "flux", options: { voice: "haley" } },
  speech_to_speech: { provider: "google", model: "gemini-3.8-live" },
  speech_to_text: { provider: "morse", model: "morse" },
} } } } } };
export const SavedVoice: Story = { args: { panel: "defaults", initial: { ...editorFixture, flowDefinition: { ...editorFixture.flowDefinition, defaults: { model_type: "llm", capabilities: {
  model_inference: { provider: "google", model: "gemini-2.5-flash" },
  text_to_speech: { provider: "deepgram", model: "flux", options: { voice: "haley" } },
  speech_to_text: { provider: "morse", model: "morse" },
} } } } } };
export const LegacyModel: Story = { args: { panel: "defaults", initial: { ...editorFixture, flowDefinition: { ...editorFixture.flowDefinition, defaults: { model_type: "llm", capabilities: {
  model_inference: { provider: "google", model: "gemini-2.5-flash" },
  text_to_speech: { provider: "deepgram", model: "flux-haley-en", options: { encoding: "linear16", sample_rate: 48000 } },
  speech_to_text: { provider: "morse", model: "morse" },
} } } } } };
// Synthetic descriptor exercises the declared list contract; it is not a runtime provider.
export const KnownVoicesFixture: Story = { args: {
  panel: "defaults",
  catalog: { text_to_speech: { fixture: [{ id: "listed-voices", name: "Story fixture", default: true, voices: { type: "list", parameter: "speaker", values: [{ id: "a", name: "Alpha", default: true }, { id: "b", name: "Beta", default: false }] } }] } },
  initial: { ...editorFixture, flowDefinition: { ...editorFixture.flowDefinition, defaults: { model_type: "llm", capabilities: {
    model_inference: { provider: "fixture", model: "test" },
    text_to_speech: { provider: "fixture", model: "listed-voices", options: { speaker: "a" } },
    speech_to_text: { provider: "morse", model: "morse" },
  } } } },
} };
export const StructuredOptionsFixture: Story = { args: { panel: "defaults", initial: { ...editorFixture, flowDefinition: { ...editorFixture.flowDefinition, defaults: { model_type: "llm", capabilities: {
  model_inference: { provider: "google", model: "gemini-2.5-flash" },
  speech_to_text: { provider: "morse", model: "morse" },
  text_to_speech: { provider: "deepgram", model: "flux", options: { voice: "hannah", encoding: "linear16", sample_rate: 48000 }, provider_options: { example: { enabled: true, values: [null, "sample"] } } },
} } } } } };


export const ZenMux: Story = {
  args: {
    panel: "defaults",
    initial: { ...editorFixture, flowDefinition: { ...editorFixture.flowDefinition, conversation_languages: ["es-MX", "en-US"],
      defaults: { model_type: "llm", capabilities: {
        model_inference: { provider: "google", model: "gemini-2.5-flash" },
        speech_to_text: { provider: "morse", model: "morse" },
        text_to_speech: { provider: "zenmux", model: "google/gemini-3.1-flash-tts-preview",
          credential_name: "office", options: { voice: "Kore" } } } } } },
  },
};

const missingHandler = structuredClone(editorFixture);
missingHandler.flowDefinition.incoming_call!.handled_by = "";
export const MissingHandler: Story = {
  args: { initial: missingHandler, theme: "light" },
  play: async ({ canvasElement }) => {
    await expect(within(canvasElement).getByRole("combobox", { name: "Handled by" })).toHaveTextContent("Choose a handler");
  },
};

const transferHandler = structuredClone(editorFixture);
transferHandler.flowDefinition.incoming_call!.handled_by = "specialist";
export const TransferOnlyHandler: Story = {
  args: { initial: transferHandler, theme: "light" },
  play: async ({ canvasElement }) => {
    await expect(within(canvasElement).getByText(/Choose another handler/)).toBeVisible();
  },
};

const recovery = structuredClone(editorFixture);
recovery.flowDefinition.participants.caller = { type: "human", connection: { service: "asterisk_demo", connection_type: "sip", mode: "receive", admission: "start_call", number: "1001" } };
recovery.flowDefinition.participants.specialist = { type: "human", connection: { service: "asterisk_demo", connection_type: "sip", mode: "dial", number: "1002" } };
recovery.flowDefinition.transfer_policy = { recovery_destination: "specialist" };
export const SpeechRecovery: Story = {
  args: { initial: recovery, panel: "advanced", theme: "light" },
  play: async ({ canvasElement }) => {
    await expect(within(canvasElement).getByText(/SIP connection cannot transfer/)).toBeVisible();
  },
};

export const PhoneHandler: Story = {
  args: { backup: "second", theme: "light" },
  play: async ({ canvasElement }) => {
    const canvas = within(canvasElement);
    await expect(canvas.getByRole("combobox", { name: "Handled by" })).toHaveTextContent(/^Librarian$/);
    await expect(canvas.getByRole("combobox", { name: "If unanswered" })).toHaveTextContent("Backup librarian");
    await expect(canvas.queryByRole("spinbutton")).toBeNull();
  },
};
export const MissingBackup: Story = {
  args: { backup: "former_desk", theme: "light" },
  play: async ({ canvasElement }) => {
    await expect(within(canvasElement).getByText(/Choose another backup/)).toBeVisible();
  },
};
export const AgentBackupReadOnly: Story = {
  args: { backup: "reception", initial: { ...editorFixture, readOnly: true }, theme: "light" },
  play: async ({ canvasElement }) => {
    await expect(within(canvasElement).getByRole("combobox", { name: "If unanswered" })).toBeDisabled();
  },
};
