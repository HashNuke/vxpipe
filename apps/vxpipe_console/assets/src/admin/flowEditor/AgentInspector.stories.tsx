import { withStoryVoiceCatalog } from "./withStoryVoiceCatalog";
import { toolCatalogFixture } from "./toolCatalogFixture";
import { useState } from "react";
import type { Meta, StoryObj } from "@storybook/react-vite";
import { expect, userEvent, within } from "storybook/test";
import { EditorTheme } from "./EditorTheme";
import { AgentInspector, type AgentInspectorTab } from "./agent-inspector";
import { editorStoryFixture as editorFixture } from "./editorFixtures";
import { modelCatalogFixture } from "../modelCatalogFixtures";
import type { ToolCatalog } from "./inspectorTypes";
import type { SourceDocument } from "./types";
import { validateSource } from "./validation";
import { recommendedSelection } from "./seed";
import "../admin.css";

type Props = { theme: "light" | "dark"; initial: SourceDocument; initialTab: AgentInspectorTab; toolCatalog?: ToolCatalog };
function AgentInspectorStory({ theme, initial, initialTab, toolCatalog = toolCatalogFixture }: Props) {
  const [document, onChange] = useState(initial);
  const [participantKey, onRenamed] = useState("intake");
  const [tab, onTabChange] = useState(initialTab);
  return <EditorTheme theme={theme}><main className="min-h-screen bg-muted p-0 sm:p-6"><div className="mx-auto h-dvh min-h-[32rem] w-full max-w-[34rem] overflow-hidden border border-border bg-background sm:h-[calc(100dvh-3rem)] sm:rounded-md">
    {Object.hasOwn(document.source.participants, participantKey) ? <AgentInspector document={document} onChange={onChange} issues={validateSource(document.source)} catalog={modelCatalogFixture} lookups={{ telephonyServices: [], credentialNames: { deepgram: ["production"] }, mcpIntegrations: ["calendar", "support"], toolCatalog }} participantKey={participantKey} onRenamed={onRenamed} tab={tab} onTabChange={onTabChange} /> : <p className="p-4 text-sm text-muted-foreground">Participant removed.</p>}
  </div></main></EditorTheme>;
}
const initial = structuredClone(editorFixture);
initial.source.defaults = { model_type: "llm", capabilities: {
  model_inference: { provider: "google", model: "gemini-2.5-flash" },
  text_to_speech: { provider: "deepgram", model: "flux", options: { voice: "hannah" } },
  speech_to_text: { provider: "morse", model: "morse" },
} };
initial.source.participants.reviewer = { type: "agent", prompt: "Help with billing questions.", description: "Billing specialist" };
const voice = structuredClone(initial);
voice.source.participants.intake!.capabilities = { text_to_speech: { provider: "deepgram", model: "flux", options: { voice: "haley" } } };
const speechToSpeech = structuredClone(initial);
speechToSpeech.source.defaults = { model_type: "speech_to_speech", capabilities: {
  speech_to_speech: recommendedSelection(modelCatalogFixture, "speech_to_speech", "google"),
  speech_to_text: { provider: "morse", model: "morse" },
} };
const fixed = structuredClone(initial);
if (fixed.source.participants.intake?.type === "agent") fixed.source.participants.intake.first_message = { mode: "fixed_text", text: "Hello, how can I help you today?" };
const tools = structuredClone(initial);
if (tools.source.participants.intake?.type === "agent") tools.source.participants.intake.tools = {
  get_current_time: { type: "platform", tool: "get_current_time" },
  calendar__find_slots: { type: "mcp", integration: "calendar", tool: "find_slots", conversation_mode: "non_blocking" },
  hangup: { type: "platform", tool: "hangup" },
};
const invalidLegacyTransfer = structuredClone(initial);
if (invalidLegacyTransfer.source.participants.intake?.type === "agent") invalidLegacyTransfer.source.participants.intake.transfer_history = { mode: "last_n_spoken", turns: 0 };
const emptyVariables = structuredClone(initial);
delete emptyVariables.source.call_variables;
const intake = emptyVariables.source.participants.intake;
if (intake?.type === "agent") delete intake.variable_permissions;
const meta = {
  decorators: [withStoryVoiceCatalog],
  title: "Vxpipe/Console/Flow editor/components/Agent inspector",
  component: AgentInspectorStory,
  parameters: { layout: "fullscreen" },
  args: { theme: "dark", initial, initialTab: "prompt" },
  argTypes: { theme: { control: "select", options: ["dark", "light"] } },
} satisfies Meta<typeof AgentInspectorStory>;
export default meta;
type Story = StoryObj<typeof meta>;
// Adapted from the committed Callpipe component and page stories.
export const AgentInspectorDefault: Story = { play: async ({ canvasElement }) => {
  const canvas = within(canvasElement);
  await expect(canvas.findByLabelText("Participant name")).resolves.toHaveValue("intake");
  await expect(canvas.findByRole("tab", { name: "Data" })).resolves.toBeInTheDocument();
} };
export const AgentVariables: Story = { args: { initialTab: "variables" }, play: async ({ canvasElement }) => {
  const canvas = within(canvasElement);
  await expect(canvas.findByRole("combobox", { name: "appointment access for intake" })).resolves.toHaveTextContent("Read and write");
  await expect(canvas.queryByRole("button", { name: "Add section" })).not.toBeInTheDocument();
} };
export const EmptyAgentVariables: Story = { args: { initialTab: "variables", initial: emptyVariables } };
export const ReadOnlyAgentVariables: Story = { args: { initialTab: "variables", initial: { ...initial, readOnly: true } } };
export const AgentTransfers: Story = { args: { initialTab: "transfers" }, play: async ({ canvasElement }) => {
  const canvas = within(canvasElement);
  const destinations = within(await canvas.findByRole("region", { name: "Allowed destinations" }));
  await expect(destinations.getByText("specialist")).toBeInTheDocument();
  await expect(destinations.queryByText("Human destination")).not.toBeInTheDocument();
  await expect(canvas.findByRole("button", { name: "Add destination" })).resolves.toBeInTheDocument();
} };
export const InvalidLegacyTransfer: Story = { args: { initialTab: "transfers", initial: invalidLegacyTransfer } };
export const VoiceAndModel: Story = { name: "Models", args: { initialTab: "voice", initial: voice } };
export const SpeechToSpeech: Story = { args: { initialTab: "voice", initial: speechToSpeech } };
const inactiveOverride = structuredClone(initial);
if (inactiveOverride.source.participants.intake?.type === "agent") {
  inactiveOverride.source.participants.intake.model_type = "llm";
  inactiveOverride.source.participants.intake.capabilities = {
    text_to_speech: { provider: "deepgram", model: "flux", options: { voice: "haley" }, credential_name: "distinct" },
    speech_to_speech: { provider: "google", model: "gemini-3.8-live" },
  };
}
export const InactiveOverrideVisible: Story = { args: { initialTab: "voice", initial: inactiveOverride } };
export const FixedFirstMessage: Story = { args: { initial: fixed } };
export const Tools: Story = { args: { initialTab: "tools", initial: tools } };
const savedConnection = "00000001-0000-4000-8000-000000000001";
export const SavedMcpTools: Story = { args: { initialTab: "tools", toolCatalog: {
  mcpAvailable: true,
  integrationLabels: { [savedConnection]: "mimepad" },
  tools: [{ type: "mcp", integration: savedConnection, tool: "list_notes", description: "List notes.", registered_name: "mimepad__list_notes" }],
} } };
export const Presence: Story = { name: "Media", args: { initialTab: "presence" } };
export const ReadOnly: Story = { args: { initial: { ...fixed, readOnly: true } } };
export const AddToolSource: Story = { args: { initialTab: "tools", initial: tools }, play: async ({ canvasElement }) => {
  await userEvent.click(await within(canvasElement).findByRole("button", { name: "Add tool" }));
  await expect(within(canvasElement.ownerDocument.body).findByRole("dialog")).resolves.toBeInTheDocument();
} };
export const AddToolOptions: Story = { args: { initialTab: "tools", initial: tools }, play: async ({ canvasElement }) => {
  await userEvent.click(await within(canvasElement).findByRole("button", { name: "Edit calendar · find_slots" }));
  await expect(within(canvasElement.ownerDocument.body).findByRole("combobox", { name: "Conversation mode" })).resolves.toHaveTextContent("Non-blocking");
} };

export const McpToolSelection: Story = { args: { initialTab: "tools", initial: tools }, play: async ({ canvasElement }) => {
  await userEvent.click(await within(canvasElement).findByRole("button", { name: "Add tool" }));
  const page = within(canvasElement.ownerDocument.body);
  await userEvent.click(await page.findByRole("button", { name: "calendar" }));
  await userEvent.click(await page.findByRole("checkbox", { name: "book_slot" }));
  await expect(page.findByRole("button", { name: "Add 1 tool" })).resolves.toBeEnabled();
} };

export const McpAllTools: Story = { args: { initialTab: "tools", initial: tools }, play: async ({ canvasElement }) => {
  await userEvent.click(await within(canvasElement).findByRole("button", { name: "Add tool" }));
  const page = within(canvasElement.ownerDocument.body);
  await userEvent.click(await page.findByRole("button", { name: "calendar" }));
  await userEvent.click(await page.findByRole("checkbox", { name: "Include all tools" }));
  await userEvent.click(await page.findByRole("checkbox", { name: "Non-blocking book_slot" }));
  await expect(page.queryByRole("combobox", { name: "Conversation mode" })).not.toBeInTheDocument();
  await expect(page.findByRole("button", { name: "Add 17 tools" })).resolves.toBeEnabled();
} };
