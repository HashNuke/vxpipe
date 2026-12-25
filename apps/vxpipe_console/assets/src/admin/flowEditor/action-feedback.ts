import { actionOutcome, type ActionFeedback, type ActionResult } from "./errorPresentation";
import { backendIssue, backendIssues, retainBackendIssue } from "./issues";
import type { FlowDefinition, SourceIssue } from "./types";
export type EditorActionFeedback = {
  toast: ActionFeedback | null;
  backend?: SourceIssue;
  backendIssues?: SourceIssue[];
  saveDisabled: boolean;
  authoringDisabled: boolean;
  sessionExpired: boolean;
};
export function emptyActionFeedback(): EditorActionFeedback {
  return { toast: null, saveDisabled: false, authoringDisabled: false, sessionExpired: false };
}
function retainAll(issues: SourceIssue[], previous: FlowDefinition, next: FlowDefinition, nextClientIssues?: SourceIssue[]): SourceIssue[] {
  return issues.flatMap((issue) => {
    const retained = retainBackendIssue(issue, previous, next, nextClientIssues);
    return retained ? [retained] : [];
  });
}
export function applyActionResult(previous: EditorActionFeedback, current: FlowDefinition, action: "save" | "publish", result: ActionResult, submitted = current, currentClientIssues?: SourceIssue[]): EditorActionFeedback {
  const toast = actionOutcome(current, action, result);
  const issue = backendIssue(current, result);
  const listed = backendIssues(current, result);
  const explicitList = result.error?.validationErrors ?? result.validationErrors;
  const hasExplicitList = Array.isArray(explicitList) && explicitList.length > 0;
  // The top-level publish aggregate stays in the toast; per-field fallback uses
  // only the populated draft list so a stale aggregate cannot outlive its children.
  const backend = action === "save" && toast.tone === "success" ? undefined
    : hasExplicitList ? undefined
    : issue ? retainBackendIssue(issue, submitted, current, currentClientIssues) : previous.backend;
  const backendIssuesRetained = action === "save" && toast.tone === "success"
    ? (listed.length ? retainAll(listed, submitted, current, currentClientIssues) : undefined)
    : listed.length ? retainAll(listed, submitted, current, currentClientIssues) : previous.backendIssues;
  return { toast, backend, ...(backendIssuesRetained?.length ? { backendIssues: backendIssuesRetained } : {}),
    saveDisabled: previous.saveDisabled || !!toast.disableSave,
    authoringDisabled: previous.authoringDisabled || !!toast.disableAuthoring,
    sessionExpired: previous.sessionExpired || !!toast.sessionExpired,
  };
}
export function feedbackAfterEdit(previous: EditorActionFeedback, before: FlowDefinition, next: FlowDefinition, nextClientIssues?: SourceIssue[]): EditorActionFeedback {
  const hadList = !!previous.backendIssues?.length;
  const backendIssues = previous.backendIssues?.length ? retainAll(previous.backendIssues, before, next, nextClientIssues) : previous.backendIssues;
  const retained = retainBackendIssue(previous.backend, before, next, nextClientIssues);
  // A populated draft list replaces the top-level aggregate for field fallback.
  const backend = hadList && previous.backend?.code === "flow_not_publishable" ? undefined : retained;
  return { ...previous, backend, ...(backendIssues?.length ? { backendIssues } : { backendIssues: undefined }) };
}
