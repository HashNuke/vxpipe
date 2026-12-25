import { addParticipantWithDefaults } from "./participants";
import { expect, test } from "vitest";
import { editorFixture } from "./editorFixtures";
import { createEditorState, editorReducer, isDirty } from "./editor-state";

const document = structuredClone(editorFixture);
document.flowDefinition.defaults = {
  model_type: "llm",
  capabilities: {
    model_inference: { provider: "google", model: "gemini-2.5-flash" },
    text_to_speech: { provider: "morse", model: "morse" },
    speech_to_text: { provider: "morse", model: "morse" },
  },
};
const saved = () => createEditorState({ document, saved: { flowId: "appointments", revision: 3, publishedRevision: 2 } });
const editName = (state: ReturnType<typeof saved>, name: string) => editorReducer(state, { type: "edit", document: { ...state.document, flowDefinition: { ...state.document.flowDefinition, name } } });

test("new documents are unsaved; loaded sources keep their exact baseline", () => {
  expect(isDirty(createEditorState({ document }))).toBe(true);
  const state = saved();
  expect(isDirty(state)).toBe(false);
  expect(state.document).toEqual(document);
  expect(isDirty(editName(state, "Changed"))).toBe(true);
  expect(isDirty(editName(editName(state, "Changed"), document.flowDefinition.name!))).toBe(false);
});

test("saving snapshots the submitted source and preserves later edits on success", () => {
  const state = editorReducer(editName(saved(), "Submitted"), { type: "start", action: "save" });
  expect(state.pending).toMatchObject({ id: 1, action: "save", flowId: "appointments", flowDefinition: { name: "Submitted" } });
  const edited = editName(state, "Still editing");
  const completed = editorReducer(edited, { type: "complete", id: 1, result: { status: 201, revision: 4 } });
  expect(completed.document.flowDefinition.name).toBe("Still editing");
  expect(completed.saved?.revision).toBe(4);
  expect(completed.saved?.publishedRevision).toBe(2);
  expect(completed.pending).toBeUndefined();
  expect(isDirty(completed)).toBe(true);
  expect(isDirty(editName(completed, "Submitted"))).toBe(false);
  expect(completed.feedback.toast?.message).toBe("Draft saved");
});

test("a first save records the server ID and makes an unchanged new flow publishable", () => {
  const pending = editorReducer(createEditorState({ document }), { type: "start", action: "save" });
  const complete = editorReducer(pending, { type: "complete", id: 1, result: { status: 201, flowId: "new-id", revision: 1 } });
  expect(isDirty(complete)).toBe(false);
  expect(editorReducer(complete, { type: "start", action: "publish" }).pending).toMatchObject({ flowId: "new-id", revision: 1, action: "publish" });
});

test("client errors block requests and editing only updates validation, without a new toast", () => {
  const invalid = editName(saved(), "x".repeat(257));
  expect(invalid.clientIssues).toHaveLength(1);
  expect(invalid.feedback.toast).toBeNull();
  const blocked = editorReducer(invalid, { type: "start", action: "save" });
  expect(blocked.pending).toBeUndefined();
  expect(blocked.feedback.toast?.message).toBe("Fix 1 issue before saving");
  expect(editName(blocked, "Fixed").clientIssues).toEqual([]);
});

test("pending actions and read-only documents cannot start requests", () => {
  const state = saved();
  const saving = editorReducer(state, { type: "start", action: "save" });
  expect(editorReducer(saving, { type: "start", action: "publish" })).toBe(saving);
  const readOnly = createEditorState({ document: { ...document, readOnly: true } });
  expect(editName(readOnly, "Forbidden")).toBe(readOnly);
  expect(editorReducer(readOnly, { type: "start", action: "save" })).toBe(readOnly);
});

test("failures retain draft and baseline; permission gates survive further edits", () => {
  const edited = editName(saved(), "Keep me");
  const saving = editorReducer(edited, { type: "start", action: "save" });
  const failed = editorReducer(saving, { type: "complete", id: 1, result: { status: 403, error: { code: "authoring_forbidden" } } });
  expect(failed.document).toEqual(edited.document);
  expect(failed.saved).toEqual(edited.saved);
  expect(isDirty(failed)).toBe(true);
  const retry = editorReducer(editName(failed, "Keep this too"), { type: "start", action: "save" });
  expect(retry.pending).toBeUndefined();
  expect(retry.feedback.authoringDisabled).toBe(true);
});

test("publication marks the submitted revision even if the operator has since edited", () => {
  const pending = editorReducer(saved(), { type: "start", action: "publish" });
  const complete = editorReducer(editName(pending, "Next draft"), { type: "complete", id: 1, result: { status: 200, revision: 3 } });
  expect(complete.saved?.publishedRevision).toBe(3);
  expect(complete.document.flowDefinition.name).toBe("Next draft");
  expect(isDirty(complete)).toBe(true);
});

test("explicit reload ignores old responses and never reuses their request IDs", () => {
  const pending = editorReducer(saved(), { type: "start", action: "save" });
  const reloaded = editorReducer(pending, { type: "load", snapshot: { document, saved: { flowId: "appointments", revision: 5, publishedRevision: 2 } } });
  const next = editorReducer(reloaded, { type: "start", action: "save" });
  expect(next.pending?.id).toBe(2);
  expect(editorReducer(next, { type: "complete", id: 1, result: { status: 201, revision: 4 } })).toBe(next);
});

test("incomplete success metadata is retryable and never claims the draft was saved", () => {
  const pending = editorReducer(createEditorState({ document }), { type: "start", action: "save" });
  const result = editorReducer(pending, { type: "complete", id: 1, result: { status: 201, revision: 1 } });
  expect(result.saved).toBeUndefined();
  expect(isDirty(result)).toBe(true);
  expect(result.feedback.toast).toMatchObject({ tone: "error", action: "retry" });
});

test("authoritative publication metadata survives repeated saves and a no-op publish", () => {
  const publication = { version: 1, revision: 2, unpublishedChanges: false, draftSavedAt: "2026-11-17T12:00:00Z",
    history: [{ version: 1, publishedAt: "2026-11-17T11:00:00Z" }] };
  let state = createEditorState({ document, saved: { flowId: "appointments", revision: 3, publishedRevision: 2, publication } });
  for (const revision of [4, 5]) {
    state = editorReducer(state, { type: "start", action: "save" });
    state = editorReducer(state, { type: "complete", id: state.pending!.id, result: { status: 201, revision, publication } });
    expect(state.saved?.publication?.version).toBe(1);
    expect(state.feedback.toast?.message).toBe("Draft saved");
  }
  state = editorReducer(state, { type: "start", action: "publish" });
  state = editorReducer(editName(state, "Edits made while publishing"), { type: "complete", id: state.pending!.id,
    result: { status: 200, revision: 5, publication } });
  expect(state.saved?.publishedRevision).toBe(2);
  expect(state.saved?.publication?.history).toEqual(publication.history);
  expect(state.feedback.toast?.message).toBe("Version 1 published");
  expect(isDirty(state)).toBe(true);
});

test("a save applies backend question IDs to the submitted snapshot and to reordered live edits", async () => {
  const { setGuardrailQuestions } = await import("./guardrails");
  const { setCapability } = await import("./edits");
  const { renameParticipant } = await import("./participants");
  let draft = setCapability(document, null, "decisions", { provider: "openai", model: "gpt-6-luna" });
  const first = { question: "In scope?", required_answer: "yes" as const };
  const second = { ...first };
  draft = setGuardrailQuestions(draft, "intake", "before_turn", [first, second]);
  const pending = editorReducer(createEditorState({ document: draft }), { type: "start", action: "save" });
  const agent = pending.document.flowDefinition.participants.intake!;
  if (agent.type !== "agent") throw Error("Expected an agent");
  const [a, b] = agent.guardrails!.before_turn!;
  const reordered = setGuardrailQuestions(pending.document, "intake", "before_turn", [b!, a!, { ...first }]);
  const edited = editorReducer(pending, { type: "edit", document: renameParticipant(reordered, "intake", "front") });
  const reply = setGuardrailQuestions(draft, "intake", "before_turn", [{ ...first, id: "q_first" }, { ...second, id: "q_second" }]);
  const completed = editorReducer(edited, { type: "complete", id: 1, result: { status: 201, revision: 1, flowId: "test", savedSource: reply.flowDefinition } });
  const live = completed.document.flowDefinition.participants.front!;
  if (live.type !== "agent") throw Error("Expected renamed agent");
  expect(live.guardrails?.before_turn?.map(q => q.id)).toEqual(["q_second", "q_first", undefined]);
  expect(completed.savedSource).toEqual(reply.flowDefinition);
  expect(isDirty(completed)).toBe(true);
});

test("a committed new draft with unavailable IDs can be reloaded without repeating the create or publish", () => {
  const pending = editorReducer(createEditorState({ document }), { type: "start", action: "publish" });
  const completed = editorReducer(pending, { type: "complete", id: 1, result: { status: 201, revision: 1, flowId: "created", questionIdsUnavailable: true } });
  expect(completed.saved).toMatchObject({ flowId: "created", revision: 1 });
  expect(completed.pending).toBeUndefined();
  expect(completed.feedback.toast).toMatchObject({ action: "reload" });
  expect(editorReducer(completed, { type: "start", action: "save" }).pending).toBeUndefined();
});

test.each([
  { storedFloor: 0, watermark: undefined, expected: "p8" },
  { storedFloor: 10, watermark: undefined, expected: "p11" },
  { storedFloor: 0, watermark: 12, expected: "p13" },
])("a source replacement cannot recycle an allocated participant ($expected)", ({ storedFloor, watermark, expected }) => {
  const initial = structuredClone(document);
  initial.flowDefinition.participants.p7 = {type: "agent", prompt: "Legacy."};
  if (watermark) initial.flowDefinition.participant_key_sequence = watermark;
  const opened = createEditorState({ document: { ...initial, participantKeyFloor: storedFloor }, saved: {flowId: "appointments", revision: 1, publishedRevision: null} });
  const replaced = editorReducer(opened, {type: "edit", document: structuredClone(document)});
  expect(addParticipantWithDefaults(replaced.document, "agent").key).toBe(expected);
  expect(replaced.document.flowDefinition).toEqual(document.flowDefinition);
});

test("unrelated edits clear stale drafts but retain independent backend errors", () => {
  const ttsPath = ["defaults", "capabilities", "text_to_speech"];
  const draft = { code: "missing_model_selection", path: ttsPath, reason: "intake requires text_to_speech." };
  const service = { code: "provider_credential_unavailable", path: ["defaults", "capabilities", "model_inference"], reason: "No usable google credential" };
  const opened = createEditorState({ document: structuredClone(document),
    saved: { flowId: "appointments", revision: 3, publishedRevision: null },
    validationErrors: [draft, service] });
  expect(opened.feedback.backendIssues).toHaveLength(2);
  const renamed = editorReducer(opened, { type: "edit",
    document: { ...opened.document, flowDefinition: { ...opened.document.flowDefinition, name: "Renamed" } } });
  expect(renamed.feedback.backendIssues).toEqual([service]);
});

test("persisted draft issues initialize feedback on open and reload", async () => {
  const { createEditorApi } = await import("./editor-api");
  const { mergeBackendIssues } = await import("./issues");
  const ttsPath = ["defaults", "capabilities", "text_to_speech"];
  const first = { code: "missing_model_selection", path: ttsPath, reason: "intake requires text_to_speech for agent replies." };
  const second = { code: "missing_model_selection", path: ttsPath, reason: "specialist briefing requires text_to_speech." };
  const fetch = () => Promise.resolve(new Response(JSON.stringify({ flow: {
    flow_id: "appointments", revision: 3, latest_revision: 3, published_revision: null,
    flow_definition: structuredClone(document.flowDefinition), validation_errors: [first, second] } })));
  const api = createEditorApi("tenant", "csrf", fetch);
  const snapshot = await api.read("appointments", new AbortController().signal);
  expect(snapshot.validationErrors).toEqual([first, second]);
  const opened = createEditorState(snapshot);
  expect(opened.feedback.backendIssues).toHaveLength(2);
  const merged = mergeBackendIssues(opened.clientIssues, opened.feedback.backendIssues ?? []);
  expect(merged.filter((issue) => issue.code === "missing_model_selection" && JSON.stringify(issue.path) === JSON.stringify(ttsPath))).toHaveLength(2);
  const reloaded = editorReducer(opened, { type: "load", snapshot: { ...snapshot, saved: { ...snapshot.saved!, revision: 4 } } });
  expect(reloaded.feedback.backendIssues).toHaveLength(2);
  expect(reloaded.saved?.revision).toBe(4);
});
