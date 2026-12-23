import { useEditorStoryExit } from "./useEditorStoryExit";
import { demoTenant } from "../flowFixtures";
import { toolCatalogFixture } from "./toolCatalogFixture";
import { manyStoryPhoneNumbers, storyPhoneNumbers, storyTelnyx } from "./phone-number-fixtures";
import { useMemo, useState } from "react";
import { createWebhookClient, type Webhook } from "./webhook-client";
import type { Meta, StoryObj } from "@storybook/react-vite";
import { expect, userEvent, waitFor, within } from "storybook/test";
import { modelCatalogFixture } from "../modelCatalogFixtures";
import { withStoryVoiceCatalog } from "./withStoryVoiceCatalog";
import { EditorPageState } from "./editor-page-state";
import type { EditorResult, EditorSnapshot } from "./editor-state";
import { EditorTheme } from "./EditorTheme";
import { FlowEditor } from "./flow-editor";
import { pageSnapshot, type EditorScenario } from "./page-fixtures";
import "../admin.css";

import { setAgentModelMode } from "./agent-models";

function storyWebhooks(dataDestinations: Webhook[]) {
  return createWebhookClient("demo", "fixture", async () =>
    Response.json({ id: crypto.randomUUID() }, { status: 201 }), dataDestinations);

}

type Props = { dataDestinations?: Webhook[]; manyNumbers?: boolean; initialDocument?: EditorSnapshot["document"]; transferExample?: boolean; guardrailsExample?: boolean; guardrailMode?: "llm" | "speech_to_speech"; conversationLanguages?: string[]; theme: "dark" | "light"; scenario: EditorScenario; outcome?: EditorResult; firstOutcome?: EditorResult; pageStatus?: "loading" | "flow-error" | "catalog-error" };
// Adapted from Callpipe's flow_editor.stories: whole-page fixtures and real UI actions.
function FlowEditorStory({ dataDestinations, manyNumbers, initialDocument, theme, scenario, outcome, firstOutcome, pageStatus, conversationLanguages, transferExample, guardrailsExample, guardrailMode = "llm" }: Props) {
  const { leaving, links } = useEditorStoryExit(demoTenant.key, theme);
  const [retried, setRetried] = useState(false);
  const [revision, setRevision] = useState(() => pageSnapshot(scenario).saved?.revision ?? 0);
  const webhooks = useMemo(() => dataDestinations && storyWebhooks(dataDestinations), [dataDestinations]);
  if (leaving) return null;
  const latestRevision = scenario === "historical" ? {
    href: `./iframe.html?id=vxpipe-console-flow-editor-page--default&viewMode=story&args=theme:${theme}`,
  } : undefined;
  const snapshot = pageSnapshot(scenario);
  if (initialDocument) snapshot.document = initialDocument;
  if (transferExample) {
    snapshot.document = setAgentModelMode(snapshot.document, "intake", guardrailMode);
    const { participants } = snapshot.document.source;
    participants.scheduling = { type: "agent", prompt: "Help the caller arrange a follow-up appointment. Confirm their preferred date and time, then repeat the booking details." };
    participants.billing = { type: "agent", prompt: "Help the caller with billing questions. Ask which appointment they are calling about before discussing their account." };
    if (participants.intake?.type === "agent") participants.intake.transfers = ["specialist", "scheduling"];
  }
  if (guardrailsExample) {
    const source = snapshot.document.source;
    source.schema_version = "20261128.01";
    source.defaults ??= { model_type: "llm", capabilities: {} };
    source.defaults.model_type ??= "llm";
    source.defaults.capabilities ??= {};
    source.defaults.capabilities.model_inference ??= { provider: "google", model: "gemini-2.5-flash" };
    source.defaults.capabilities.text_to_speech ??= { provider: "deepgram", model: "flux", options: { voice: "hannah" } };
    source.defaults.capabilities.speech_to_text ??= { provider: "morse", model: "morse" };
    source.defaults.capabilities.decisions ??= { provider: "openai", model: "gpt-6-luna" };
    const intake = source.participants.intake;
    if (intake?.type === "agent") intake.guardrails = {
      before_turn: [{ question: "Is the caller asking about their own account?", required_answer: "yes" }],
      after_turn: [{ question: "Does this response disclose another patient’s details?", required_answer: "no", probability_threshold: 0.75, response: "I can only discuss your own account." }],
      before_outgoing_transfer: [{ question: "Is the requested destination unrelated to the caller’s issue?", required_answer: "no", response: "Ask which department the caller needs." }],
    };
    const scheduling = source.participants.scheduling;
    if (scheduling?.type === "agent") scheduling.guardrails = {
      before_outgoing_transfer: [{ question: "Is the appointment reference missing?", required_answer: "yes" }],
    };
  }
  if (conversationLanguages) snapshot.document.source.conversation_languages = conversationLanguages;
  return <EditorTheme theme={theme}>{pageStatus && !retried ? <EditorPageState status={pageStatus === "loading" ? "loading" : "error"} resource={pageStatus === "catalog-error" ? "catalog" : "flow"} backHref={links.backHref} onRetry={() => setRetried(true)} />
    : <FlowEditor latestRevision={latestRevision} key={scenario} snapshot={snapshot} catalog={modelCatalogFixture} lookups={{ asteriskAccounts: [], phoneNumbers: manyNumbers ? manyStoryPhoneNumbers : storyPhoneNumbers, telephonyServices: scenario === "outgoing" ? [{ key: "office-phone", name: "Office phone", provider: "telnyx" as const }] : [storyTelnyx], credentialNames: { google: ["primary"] }, mcpIntegrations: ["calendar"], toolCatalog: { ...toolCatalogFixture, webhooks } }}
      {...links} onReload={async () => {
        const next = revision + 1;
        setRevision(next);
        return { ...pageSnapshot("default"), saved: { flowId: "appointments", revision: next, publishedRevision: null } };
      }}
      execute={async (request) => {
        if (firstOutcome && request.id === 1) return firstOutcome;
        if (outcome) return outcome;
        if (request.action === "publish") return { status: 200, revision: request.revision };
        const next = revision + 1; setRevision(next);
        return { status: 201, revision: next, flowId: "appointments" };
      }} />}</EditorTheme>;
}
const meta = { title: "Vxpipe/Console/Flow Editor/Page", component: FlowEditorStory, decorators: [withStoryVoiceCatalog], parameters: { layout: "fullscreen" }, args: { theme: "dark", scenario: "default" } } satisfies Meta<typeof FlowEditorStory>;
export default meta;
type Story = StoryObj<typeof meta>;

async function saveDraft(body: ReturnType<typeof within>) {
  await userEvent.click(body.getByRole("button", { name: "More actions" }));
  await userEvent.click(await body.findByRole("menuitem", { name: "Save as draft" }));
}

function actionStory(outcome: EditorResult, message: string, action: "Save as draft" | "Publish" = "Save as draft", scenario: EditorScenario = "default"): Story {
  return { args: { outcome, scenario }, play: async ({ canvasElement }) => {
    const body = within(canvasElement.ownerDocument.body);
    if (action === "Save as draft") await saveDraft(body);
    else await userEvent.click(body.getByRole("button", { name: action }));
    const notification = await body.findByLabelText("Notification");
    await expect(within(notification).getByText(message)).toBeVisible();
  } };
}
export const RecordingUnavailable = actionStory({
  status: 201, revision: 3, validationWarnings: [{ code: "recording_unavailable", path: ["media_policy", "record_audio"] }],
}, "Draft saved — recording requested but this installation cannot record new calls. The call will proceed without being recorded.");
export const Default: Story = { play: async ({ canvasElement }) => {
  const body = within(canvasElement.ownerDocument.body);
  await expect(body.getByRole("heading", { name: "New Patient Appointment Intake" })).toBeInTheDocument();
  await expect(body.getByRole("button", { name: "More actions" })).toBeEnabled();
} };
async function openPhoneConnection(canvasElement: HTMLElement) {
  const body = within(canvasElement.ownerDocument.body);
  await userEvent.click(await body.findByRole("button", { name: "Call settings" }));
  await userEvent.click(await body.findByRole("combobox", { name: "Incoming connection" }));
  await userEvent.click(await body.findByRole("option", { name: /Telnyx/ }));
  return body;
}

export const TelnyxPhoneNumbers: Story = { name: "Telnyx phone numbers", args: { manyNumbers: true }, play: async ({ canvasElement }) => {
  const body = await openPhoneConnection(canvasElement);
  const dialog = await body.findByRole("dialog", { name: "Telnyx phone connection" });
  const list = await body.findByRole("region", { name: "Phone number results" });
  await within(list).findByRole("radio", { name: /West Billing/ });
  const viewport = canvasElement.ownerDocument.documentElement;
  if (viewport.clientHeight >= 640) {
    const search = within(dialog).getByRole("textbox", { name: "Search phone numbers" });
    const assign = within(dialog).getByRole("button", { name: "Assign number" });
    const controls = () => [search.getBoundingClientRect().top, assign.getBoundingClientRect().top];
    const before = controls();
    list.scrollTop = list.scrollHeight;
    const after = controls();
    await expect(list.scrollTop).toBeGreaterThan(0);
    await expect(after).toEqual(before);
    await expect(dialog.scrollHeight).toBe(dialog.clientHeight);
    list.scrollTop = 0;
  }
  if (viewport.clientHeight >= 800 && viewport.clientWidth >= 768) {
    const row = within(list).getByText("Reception").closest("label")!;
    await expect(list.clientHeight).toBeGreaterThanOrEqual(row.offsetHeight * 8);
  }
} };

export const TelnyxPhoneConnection: Story = { name: "Telnyx phone connection", args: { manyNumbers: true }, play: async ({ canvasElement }) => {
  const body = await openPhoneConnection(canvasElement);
  const dropdown = await body.findByRole("combobox", { name: "Connection type" });
  await expect(dropdown).toHaveTextContent("WebSocket");
  await userEvent.click(dropdown);
  await waitFor(() => expect(body.getByRole("option", { name: "SIP: demoSupport" })).toBeVisible());
} };

const missingEntryVoice = pageSnapshot("default").document;
const { participants, defaults } = missingEntryVoice.source;
const ownVoice = defaults!.capabilities!.text_to_speech!;
for (const key of ["intake", "specialist"]) {
  const participant = participants[key]!;
  participant.capabilities = { ...participant.capabilities, text_to_speech: ownVoice };
}
delete defaults!.capabilities!.text_to_speech;
participants.__entry__ = { type: "entry", opening: { type: "text", text: "Welcome." } };

export const MissingEntryOpeningVoice: Story = { args: { initialDocument: missingEntryVoice } };
export const EntryOpensCallSettings: Story = { play: async ({ canvasElement }) => {
  const body = within(canvasElement.ownerDocument.body);
  const models = body.queryByRole("tab", { name: "Models" });
  if (models) await userEvent.click(models);
  await userEvent.click(await body.findByText("Entry", { exact: true }));
  await expect(body.findByRole("tab", { name: "Connection" })).resolves.toHaveAttribute("aria-selected", "true");
  await expect(body.getByRole("combobox", { name: "Handled by" })).toBeVisible();
  await expect(body.queryByRole("button", { name: "Agent JSON" })).not.toBeInTheDocument();
} };
export const Loading: Story = { args: { pageStatus: "loading" } };
export const LoadFailure: Story = { args: { pageStatus: "flow-error" } };
export const CatalogFailure: Story = { args: { pageStatus: "catalog-error" } };
export const NewFlow: Story = { args: { scenario: "new" } };
export const ClientValidationErrors: Story = { args: { scenario: "invalid" } };
export const SaveBlocked: Story = { args: { scenario: "invalid" }, play: async ({ canvasElement }) => {
  const body = within(canvasElement.ownerDocument.body); await saveDraft(body);
  await expect(body.getByText("Fix 2 issues before saving")).toBeVisible();
} };
export const Saved: Story = actionStory({ status: 201, revision: 4 }, "Draft saved");
export const Published: Story = actionStory({ status: 200, revision: 3 }, "Published", "Publish");
export const BackendFieldError: Story = actionStory({ status: 422, error: { code: "invalid_flow", path: ["participants", "intake", "prompt"], reason: "is required" } }, "Couldn't save: Agent intake › Prompt is required");
export const BackendUnmappedError: Story = actionStory({ status: 422, error: { code: "invalid_flow", path: ["future_field"], reason: "This field is not supported." } }, "Couldn't save: This field is not supported.");
export const NotPublishable: Story = actionStory({ status: 409, error: { code: "flow_not_publishable", path: ["participants", "intake", "prompt"], reason: "requires a supported configuration" } }, "Couldn't publish: Agent intake › Prompt requires a supported configuration", "Publish");
export const MissingCredential: Story = actionStory({ status: 422, error: { code: "provider_credential_unavailable", path: ["defaults", "capabilities", "model_inference"] } }, "No usable google credential for this tenant");
export const ProviderForbidden: Story = actionStory({ status: 403, error: { code: "provider_service_forbidden", path: ["defaults", "capabilities", "model_inference"] } }, "This tenant can't use google");
export const MissingCallerId: Story = actionStory({ status: 422, error: { code: "telephony_caller_id_missing", path: ["participants", "caller", "connection"] } }, "office-phone has no outbound caller ID number", "Save as draft", "outgoing");
export const InvalidPhoneRoute: Story = actionStory({ status: 422, error: { code: "invalid_telephony_route", path: ["participants", "caller", "connection"] } }, "The phone number isn't routable through office-phone", "Save as draft", "outgoing");
export const PrivateMaterial: Story = actionStory({ status: 422, error: { code: "private_flow_material", path: ["defaults", "capabilities", "model_inference", "provider_options"] } }, "Remove credentials or secrets from Call settings › Model inference");
export const RevisionConflict: Story = actionStory({ status: 409, error: { code: "revision_conflict" } }, "This flow changed while saving. Reload to see the latest revision");
export const NotFound: Story = actionStory({ status: 404, error: { code: "flow_not_found" } }, "This flow no longer exists");
export const AuthoringForbidden: Story = actionStory({ status: 403, error: { code: "authoring_forbidden" } }, "You don't have permission to change flows");
export const SessionExpired: Story = actionStory({ status: 401 }, "Your session expired. Changes in this tab are kept until you leave the page");
export const InvalidRequest: Story = actionStory({ status: 400, error: { code: "invalid_request" } }, "Couldn't save: the editor sent an invalid request");
export const Unavailable: Story = actionStory({ status: 503, error: { code: "flow_authoring_unavailable" } }, "Couldn't save. Try again");
export const NetworkFailure: Story = actionStory({}, "Couldn't save. Try again");
export const PublishedRevision: Story = { args: { scenario: "published" } };
export const OutgoingCall: Story = { args: { scenario: "outgoing" } };
export const HistoricalRevision: Story = { args: { scenario: "historical" }, play: async ({ canvasElement }) => {
  const canvas = within(canvasElement);
  await expect(canvas.getByText("Viewing revision 1. This saved revision is read-only.")).toBeVisible();
  await expect(canvas.getByRole("button", { name: "Publish" })).toBeDisabled();
  await expect(canvas.getByRole("link", { name: "Continue editing latest revision" })).toBeVisible();
} };
export const NarrowViewport: Story = { globals: { viewport: { value: "mobile1", isRotated: false } } };
export const LargeIntegers: Story = { args: { scenario: "large-integers" } };
export const LongContent: Story = { args: { scenario: "long" } };
export const AddParticipant: Story = { name: "Add agent", play: async ({ canvasElement }) => {
  const body = within(canvasElement.ownerDocument.body); await userEvent.click(body.getByRole("button", { name: "Add agent" }));
  await expect(body.getByRole("textbox", { name: "Agent name" })).toHaveValue("Agent");
} };
export const RenameParticipant: Story = { name: "Rename agent", play: async ({ canvasElement }) => {
  const body = within(canvasElement.ownerDocument.body); await userEvent.click(body.getByRole("button", { name: "Add agent" }));
  const name = body.getByRole("textbox", { name: "Agent name" }); await userEvent.clear(name); await userEvent.type(name, "Assistant"); await userEvent.tab();
  await expect(body.getByRole("textbox", { name: "Agent name" })).toHaveValue("Assistant");
} };
export const DrawTransfer: Story = { play: async ({ canvasElement }) => {
  const body = within(canvasElement.ownerDocument.body); await userEvent.click(body.getByRole("button", { name: "Add agent" }));
  const close = body.queryByRole("button", { name: "Close" });
  if (close) { await userEvent.click(close); await waitFor(() => expect(body.queryByRole("dialog")).not.toBeInTheDocument()); }
  await userEvent.click(body.getByLabelText("Transfer from intake")); await userEvent.click(body.getByLabelText("Transfer to Agent"));
  await userEvent.click(body.getByRole("button", { name: "More actions" }));
  await userEvent.click(body.getByRole("menuitem", { name: "JSON editor" }));
  await waitFor(() => {
    const source = JSON.parse((body.getByRole("textbox", { name: "Flow JSON" }) as HTMLTextAreaElement).value);
    expect(source.participants.intake.transfers).toContain("p1");
  });
} };
export const ShowBackendField: Story = { ...BackendFieldError, play: async (context) => {
  await BackendFieldError.play?.(context);
  const body = within(context.canvasElement.ownerDocument.body); await userEvent.click(body.getByRole("button", { name: "Show" }));
  await waitFor(() => expect(body.getByRole("textbox", { name: "Prompt" })).toHaveFocus());
} };
export const IssuesList: Story = { args: { scenario: "invalid" }, play: async ({ canvasElement }) => {
  const body = within(canvasElement.ownerDocument.body); await userEvent.click(body.getByRole("button", { name: "2 issues" }));
  await expect(body.getByRole("dialog", { name: "Flow issues" })).toBeVisible();
} };

export const InvalidAgentReplyConfiguration: Story = actionStory({ status: 422, error: {
  code: "unsupported_call_plan", path: ["participants", "intake", "capabilities", "model_inference", "model"],
  reason: "The agent reply configuration could not be validated. Review the highlighted settings.",
} }, "Couldn't save: Agent intake › Model inference The agent reply configuration could not be validated. Review the highlighted settings.");

import { FlowEditorLayoutView } from "./flow-editor-layout";
import { FlowEditorHeader } from "./editor-header";
import { FlowCanvasView } from "./flow-canvas";
import { canvasGraph } from "./flow-layout";
import { EntryHandlerView } from "./phone-routing";
import { InspectorShell } from "./inspector-primitives";

const library = pageSnapshot("default").document;
library.source.participants = {
  caller: { type: "human", name: "Library", connection: { service: "telnyx", mode: "receive", admission: "start_call", number: "+15550001000" } },
  desk: { type: "human", name: "Librarian", connection: { service: "telnyx", mode: "dial", number: "+15550001234" } },
  second: { type: "human", name: "Backup librarian", connection: { service: "telnyx", mode: "dial", number: "+15550001235" } },
};
library.source.incoming_call!.handled_by = "desk";
const libraryGraph = canvasGraph(library, "$entry");
libraryGraph.nodes[0]!.data.route = { primary: "Librarian · 20s", fallback: "Backup librarian · 15s" };
libraryGraph.nodes[0]!.position.x += 200;
for (const node of libraryGraph.nodes.slice(1)) node.position.y -= 200;
libraryGraph.edges[0]!.label = "First";
libraryGraph.edges.push({ ...libraryGraph.edges[0]!, id: "$entry-backup", target: "second",
  ariaLabel: "If unanswered, call Backup librarian", label: "If unanswered", style: { strokeDasharray: "6 4" } });

const noop = () => {};
export const HumanFirst: Story = {
  args: { theme: "light" },
  render: ({ theme }) => <EditorTheme theme={theme}>
    <FlowEditorLayoutView onSelectNode={noop} onSelectEdge={noop} inspectorTitle="Call settings"
      inspector={<InspectorShell title="Call settings" subtitle="Connection">
        <EntryHandlerView path={["incoming_call", "handled_by"]} handler="desk" readOnly onHandler={noop}
          choices={[{ value: "desk", label: "Librarian" }]} phone={{
            number: "+15550001234", seconds: 20, waitSound: "Phone ring", fallback: "second",
            alternatives: [{ kind: "phone", value: "second", label: "Backup librarian", seconds: 15 }], onFallback: noop,
          }} />
      </InspectorShell>}
      renderCanvas={actions => <FlowCanvasView {...actions} graph={libraryGraph} canConnect={() => false} onConnect={noop} />}
      renderHeader={() => <FlowEditorHeader readOnly flowName="Library" revision={1} backHref="#"
        onEditFlowName={noop} onSaveDraft={noop} onPublish={noop} onShowIssues={noop} />} />
  </EditorTheme>,
  play: async ({ canvasElement }) => {
    await expect(within(canvasElement).findByText("Backup librarian · 15s")).resolves.toBeVisible();
    await waitFor(() => expect(canvasElement.querySelector('[data-id="$entry-backup"]')).toHaveAttribute("aria-label", "If unanswered, call Backup librarian"));
  },
};
