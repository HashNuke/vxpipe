import { retainParticipantFloor } from "./participant-names";
import { applySavedIds, copyEditableSource } from "./saved-question-ids";
import type { FlowPublication } from "../flowPublication";
import { stringifySourceJson } from "./source-json";
import { applyActionResult, emptyActionFeedback, feedbackAfterEdit, type EditorActionFeedback } from "./action-feedback";
import type { ActionFeedback, ActionResult, AuthoringError } from "./errorPresentation";
import { backendIssues } from "./issues";
import type { FlowSource, SourceDocument, SourceIssue } from "./types";
import { validateSource } from "./validation";
import { editedKeys, participantRenames, snapshotKeys, type ParticipantKeys, type ParticipantRenames } from "./participant-renames";
import type { OpenedVoiceSummaries, VoiceSummaries } from "./voice-summaries";
import type { ModelCatalog } from "../modelCatalog";
import { isDraftIssueCode, isPublishBlockingIssue } from "./draft-issues";
import { voiceSelectionIssues } from "./voice-validation";

export type SavedRevision = { flowId: string; revision: number; publishedRevision: number | null; publication?: FlowPublication };
export type EditorSnapshot = { document: SourceDocument; saved?: SavedRevision; voiceSummaries?: VoiceSummaries; validationErrors?: AuthoringError[] };
export type EditorRequest = {
  id: number;
  action: "save" | "publish";
  source: FlowSource;
  flowId?: string;
  revision?: number;
  publishAfterSave?: boolean;
  participantRenames?: ParticipantRenames;
};
export type EditorState = Omit<EditorSnapshot, "voiceSummaries" | "validationErrors"> & {
  savedSource?: FlowSource;
  openedVoiceSummaries?: OpenedVoiceSummaries;
  savedKeys: ParticipantKeys;
  openedKeys: ParticipantKeys;
  submittedKeys?: ParticipantKeys;
  clientIssues: SourceIssue[];
  feedback: EditorActionFeedback;
  pending?: EditorRequest;
  nextRequestId: number;
};
export type EditorResult = ActionResult & { flowId?: string; savedSource?: FlowSource; questionIdsUnavailable?: boolean };
export type EditorEvent =
  | { type: "edit"; document: SourceDocument; rename?: { previous: string; next: string } }
  | { type: "start"; action: "save" | "publish" }
  | { type: "complete"; id: number; result: EditorResult }
  | { type: "load"; snapshot: EditorSnapshot }
  | { type: "feedback"; feedback: ActionFeedback }
  | { type: "dismiss-toast" };

export function createEditorState(snapshot: EditorSnapshot): EditorState {
  const { voiceSummaries, validationErrors, ...copy } = structuredClone(snapshot);
  copy.document = retainParticipantFloor(copy.document);
  const keys = snapshotKeys(copy.saved ? copy.document.source : undefined);
  const savedSource = copy.saved ? structuredClone(copy.document.source) : undefined;
  const openedVoiceSummaries = copy.saved && { flowId: copy.saved.flowId, revision: copy.saved.revision, summaries: voiceSummaries, source: savedSource };
  const clientIssues = validateSource(copy.document.source);
  const persisted = validationErrors?.length ? backendIssues(copy.document.source, { status: 200, validationErrors }) : [];
  const feedback = persisted.length ? { ...emptyActionFeedback(), backendIssues: persisted } : emptyActionFeedback();
  return { ...copy, savedSource,
    savedKeys: keys, openedKeys: keys, openedVoiceSummaries,
    clientIssues, feedback, nextRequestId: 1 };
}

export function isDirty(state: EditorState): boolean {
  return !state.savedSource || !!participantRenames(state.savedKeys) ||
    stringifySourceJson(state.document.source) !== stringifySourceJson(state.savedSource);
}

export function editorReducer(state: EditorState, event: EditorEvent, catalog: ModelCatalog = {}): EditorState {
  switch (event.type) {
    case "load":
      // A confirmed reload invalidates pending work without recycling its ID.
      return { ...createEditorState(event.snapshot), nextRequestId: state.nextRequestId };
    case "edit":
      if (state.document.readOnly) return state;
      return { ...state, document: retainParticipantFloor(event.document, state.document.participantKeyFloor),
        savedKeys: editedKeys(state.savedKeys, event.document.source, event.rename),
        openedKeys: editedKeys(state.openedKeys, event.document.source, event.rename),
        submittedKeys: state.submittedKeys && editedKeys(state.submittedKeys, event.document.source, event.rename),
        clientIssues: validateSource(event.document.source),
        feedback: feedbackAfterEdit(state.feedback, state.document.source, event.document.source, validateSource(event.document.source)) };
    case "dismiss-toast":
      return { ...state, feedback: { ...state.feedback, toast: null } };
    case "feedback":
      return { ...state, feedback: { ...state.feedback, toast: event.feedback } };
    case "start":
      return startAction(state, event.action, catalog);
    case "complete":
      return completeAction(state, event.id, event.result);
  }
}

function startAction(state: EditorState, action: EditorRequest["action"], catalog: ModelCatalog): EditorState {
  const publishAfterSave = action === "publish" && (!state.saved || isDirty(state));
  if (state.pending || state.document.readOnly || state.feedback.authoringDisabled || state.feedback.sessionExpired ||
    ((action === "save" || publishAfterSave) && state.feedback.saveDisabled)) return state;
  const issues = [...state.clientIssues, ...voiceSelectionIssues(state.document.source, catalog)];
  const blocking = action === "save"
    ? issues.filter((issue) => isDraftIssueCode(issue.code) === false)
    : issues.filter(isPublishBlockingIssue);
  if (blocking.length) return { ...state,
    feedback: applyActionResult(state.feedback, state.document.source, action, { clientIssues: blocking }) };
  const saving = publishAfterSave || action === "save";
  const renames = saving && participantRenames(state.savedKeys);
  return { ...state, nextRequestId: state.nextRequestId + 1, submittedKeys: saving ? snapshotKeys(state.document.source) : undefined,
    pending: { id: state.nextRequestId, action: publishAfterSave ? "save" : action,
      ...(publishAfterSave ? { publishAfterSave: true } : {}), source: copyEditableSource(state.document.source, true),
      flowId: state.saved?.flowId, revision: state.saved?.revision,
      ...(renames ? {participantRenames: renames} : {}) } };
}

function completeAction(state: EditorState, id: number, received: EditorResult): EditorState {
  const request = state.pending;
  if (!request || request.id !== id) return state;
  const flowId = received.flowId ?? request.flowId;
  const success = received.status !== undefined && received.status >= 200 && received.status < 300;
  const validRevision = Number.isSafeInteger(received.revision) && received.revision! > 0;
  const validIdentity = !!flowId && (!request.flowId || flowId === request.flowId);
  const validPublication = request.action !== "publish" || received.revision === request.revision;
  // Malformed success must not clear an unsaved draft or claim a revision was saved.
  const result = success && !(validRevision && validIdentity && validPublication) ? {} : received;
  const feedback = applyActionResult(state.feedback, state.document.source, request.action, result, request.source, state.clientIssues);
  const next = { ...state, pending: undefined, submittedKeys: undefined, feedback };
  if (feedback.toast?.tone !== "success") return next;
  if (request.action === "save") {
    const saved = { flowId: flowId!, revision: received.revision!,
      publishedRevision: received.publication ? received.publication.revision : state.saved?.publishedRevision ?? null,
      ...(received.publication ? { publication: received.publication } : {}),
    };
    const savedKeys = state.submittedKeys ?? snapshotKeys(request.source);
    if (received.questionIdsUnavailable) {
      return { ...next, saved, savedKeys, savedSource: request.source, feedback: { ...feedback, authoringDisabled: true,
        toast: { tone: "error", persistent: true, action: "reload",
          message: "Draft saved. Reload to get the assigned guardrail question IDs before saving or publishing again." } } };
    }
    // Publish the clicked snapshot, even if the user has edited again while saving.
    const savedSource = received.savedSource ? applySavedIds(request.source, received.savedSource, request.source) : request.source;
    const document = received.savedSource
      ? { ...state.document, source: applySavedIds(request.source, savedSource, state.document.source) }
      : state.document;
    return { ...next, document, savedKeys, savedSource, saved,
      ...(request.publishAfterSave ? {
        nextRequestId: state.nextRequestId + 1,
        feedback: { ...feedback, toast: null },
        pending: { id: state.nextRequestId, action: "publish" as const, source: savedSource,
          flowId: saved.flowId, revision: saved.revision },
      } : {}) };
  }
  return { ...next, saved: { ...state.saved!,
    publishedRevision: received.publication ? received.publication.revision : request.revision!,
    ...(received.publication ? { publication: received.publication } : {}),
  } };
}
