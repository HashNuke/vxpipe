import { CredentialNamesContext } from "./credential-names";
import { OpenedParticipantKeys, VoiceSummariesProvider, type VoiceSummaryTransport } from "./voice-summary-context";
import { useCallback, useEffect, useRef, useState } from "react";
import type { ModelCatalog } from "../modelCatalog";
import { ActionFailureContext } from "./action-failure-context";
import { isSaveBlockingIssue } from "./draft-issues";
import { editSource } from "./editSource";
import { FlowNameDialog } from "./editor-header";
import type { EditorSnapshot, SavedRevision } from "./editor-state";
import { EditorToast } from "./editor-toast";
import { locateIssue, type ActionFeedback } from "./errorPresentation";
import { FlowEditorLayout, type LatestRevisionLink } from "./flow-editor-layout";
import { projectGraph } from "./graph";
import { Inspector } from "./inspector";
import type { EditorLookups } from "./inspectorTypes";
import type { IssueRequest } from "./issue-context";
import { issueCounts, mergeBackendIssues } from "./issues";
import { IssuesDrawer } from "./issues-drawer";
import { LeaveEditorDialog } from "./leave-editor-dialog";
import { addParticipantWithDefaults, setTransfer } from "./participants";
import { effectiveParticipantName } from "./participant-names";
import { SourceView } from "./source-view";
import { hasUnsavedQuestions } from "./saved-question-ids";
import { JsonDraftContext, type JsonDrafts } from "./json-drafts";
import type { SourceDocument, SourceIssue } from "./types";
import { useEditor, type ExecuteEditorRequest } from "./use-editor";

export type FlowEditorProps = {
  snapshot: EditorSnapshot;
  latestRevision?: LatestRevisionLink;
  catalog: ModelCatalog;
  lookups: EditorLookups;
  execute: ExecuteEditorRequest;
  backHref: string;
  servicesHref: string;
  onNavigate: (href: string) => void;
  onReload: (signal: AbortSignal) => Promise<EditorSnapshot>;
  voiceSummaryTransport?: VoiceSummaryTransport;
  onSessionExpired?: () => void;
  onGuardChange?: (guarded: boolean) => void;
  onSaved?: (saved: SavedRevision) => void;
};
type Departure = { kind: "leave"; href: string } | { kind: "reload" };

export function FlowEditor({ snapshot, catalog, lookups, execute, backHref, servicesHref, onNavigate, onReload, voiceSummaryTransport, onSessionExpired, onGuardChange, onSaved, latestRevision }: FlowEditorProps) {
  const editor = useEditor(snapshot, execute, onSessionExpired, catalog);
  const { state, reportFeedback } = editor;
  const [selectedNodeId, setSelectedNode] = useState<string | null>(null);
  const [tab, setTab] = useState<string>();
  const [focusRequest, setFocusRequest] = useState<IssueRequest>();
  const [inspectorRequest, setInspectorRequest] = useState<number>();
  const requestId = useRef(0);
  const [issuesOpen, setIssuesOpen] = useState(false);
  const [sourceOpen, setSourceOpen] = useState(false);
  const [jsonDrafts, setJsonDrafts] = useState<JsonDrafts>({});
  const hasJsonDrafts = Object.keys(jsonDrafts).length > 0;
  const [nameDraft, setNameDraft] = useState<string | null>(null);
  const [departure, setDeparture] = useState<Departure | null>(null);
  const [reloading, setReloading] = useState(false);
  const reloadController = useRef<AbortController | undefined>(undefined);
  const dirty = (editor.dirty || hasJsonDrafts) && !state.document.readOnly;
  const guarded = dirty || !!state.pending;
  const backendList = state.feedback.backendIssues ?? (state.feedback.backend ? [state.feedback.backend] : []);
  const issues = mergeBackendIssues(editor.issues, backendList);
  const invalidModel = editor.issues.some(issue => issue.path.includes("capabilities") && isSaveBlockingIssue(issue));
  const counts = issueCounts(state.document.flowDefinition, issues);
  const document = reloading ? { ...state.document, readOnly: true } : state.document;

  useEffect(() => () => reloadController.current?.abort(), []);
  useEffect(() => { onGuardChange?.(guarded); return () => onGuardChange?.(false); }, [guarded, onGuardChange]);
  useEffect(() => { if (state.saved) onSaved?.(state.saved); }, [state.saved, onSaved]);
  useEffect(() => {
    if (!guarded) return;
    const preventLeave = (event: BeforeUnloadEvent) => { event.preventDefault(); event.returnValue = ""; };
    window.addEventListener("beforeunload", preventLeave);
    return () => window.removeEventListener("beforeunload", preventLeave);
  }, [guarded]);
  const reportFailure = useCallback((message: string) => reportFeedback({ tone: "error", persistent: true, message }), [reportFeedback]);
  function selectNode(id: string | null) { setSelectedNode(id); setTab(undefined); setFocusRequest(undefined); }
  function selectEdge(id: string) {
    const edge = projectGraph(document).edges.find((edge) => edge.id === id);
    if (!edge) return;
    selectNode(edge.source);
    setTab(edge.locked ? "connection" : "transfers");
  }
  function change(operation: (document: SourceDocument) => SourceDocument, failure: string): boolean {
    try { editor.edit(operation(state.document)); return true; }
    catch { reportFailure(failure); return false; }
  }
  function add(kind: "agent" | "human") {
    let allocated: { document: SourceDocument; key: string };
    try {
      allocated = addParticipantWithDefaults(state.document, kind);
    } catch {
      reportFailure("Couldn't add an agent. Try again.");
      return;
    }
    if (change(() => allocated.document, "Couldn't add an agent. Try again.")) {
      selectNode(allocated.key); setInspectorRequest(++requestId.current);
    }
  }
  function show(issue: SourceIssue) {
    const location = locateIssue(state.document.flowDefinition, issue.path);
    if (!location) { setIssuesOpen(true); return; }
    if (location.nodeId === "$source") { setIssuesOpen(false); setSourceOpen(true); return; }
    if (location.nodeId === "$header") { setIssuesOpen(false); setNameDraft(state.document.flowDefinition.name ?? ""); return; }
    setSelectedNode(location.nodeId === "$settings" ? null : location.nodeId);
    setTab(location.tab); setIssuesOpen(false);
    const id = ++requestId.current;
    setFocusRequest({ id, path: issue.path }); setInspectorRequest(id);
  }
  async function reload() {
    if (reloadController.current) return;
    const controller = new AbortController(); reloadController.current = controller; setReloading(true);
    try {
      const snapshot = await onReload(controller.signal);
      if (!controller.signal.aborted) { editor.load(snapshot); setJsonDrafts({}); selectNode(null); }
    } catch {
      if (!controller.signal.aborted) reportFeedback({ tone: "error", persistent: true, message: "Couldn't reload. Your changes are still here.", action: "reload" });
    } finally {
      if (!controller.signal.aborted) { reloadController.current = undefined; setReloading(false); }
    }
  }
  function depart(next: Departure) {
    if (guarded) setDeparture(next);
    else if (next.kind === "leave") onNavigate(next.href);
    else void reload();
  }
  function reviewJsonDraft() {
    const scope = Object.keys(jsonDrafts)[0];
    if (scope === "flow") setSourceOpen(true);
    else if (scope) {
      selectNode(scope.slice("participant:".length));
      setInspectorRequest(++requestId.current);
    }
  }
  function toastAction(action: NonNullable<ActionFeedback["action"]>) {
    if (action !== "show" && (state.pending || reloading)) return;
    if (action === "retry") { if (hasJsonDrafts) reviewJsonDraft(); else editor.retry(); }
    else if (action === "services") depart({ kind: "leave", href: servicesHref });
    else if (action === "reload") depart({ kind: "reload" });
    else {
      const issue = state.feedback.toast?.issue;
      if (issue) show({ code: issue.code, path: issue.path ?? [], reason: issue.reason ?? state.feedback.toast!.message });
      else setIssuesOpen(true);
    }
  }
  const inspector = <OpenedParticipantKeys value={state.openedKeys}><CredentialNamesContext value={lookups.credentialNames}><Inspector key={inspectorRequest} document={document} onChange={editor.edit} catalog={catalog} lookups={lookups} issues={issues} focusRequest={focusRequest}
    selectedNodeId={selectedNodeId} tab={tab} onTabChange={(tab) => { setTab(tab); setFocusRequest(undefined); }}
    onRenamed={selectNode} onRemoved={() => selectNode(null)} /></CredentialNamesContext></OpenedParticipantKeys>;
  const content = <JsonDraftContext value={{ drafts: jsonDrafts, setDrafts: setJsonDrafts, assigningQuestionIds: state.pending?.action === "save" && hasUnsavedQuestions(state.pending.flowDefinition) }}><ActionFailureContext value={reportFailure}>
    <FlowEditorLayout latestRevision={latestRevision} document={document} selectedNodeId={selectedNodeId} issues={counts.nodes} onSelectNode={selectNode}
      onSelectEdge={selectEdge} onAddNode={add}
      onConnect={(from, to) => { change((document) => setTransfer(document, from, to, true), "Couldn't connect these agents. Choose an agent and a transfer destination."); }}
      inspector={inspector} inspectorTitle={selectedNodeId && selectedNodeId !== "$entry" && Object.hasOwn(document.flowDefinition.participants, selectedNodeId) ? `Agent settings for ${effectiveParticipantName(document.flowDefinition, selectedNodeId)}` : "Call settings"} inspectorRequest={inspectorRequest}
      backHref={backHref} onBack={() => depart({ kind: "leave", href: backHref })} revision={state.saved?.revision} publishedRevision={state.saved?.publishedRevision ?? undefined} publication={state.saved?.publication}
      dirty={dirty} issueCount={issues.length} allIssues={issues} saving={state.pending?.action === "save"} publishing={state.pending?.action === "publish"} loading={reloading}
      saveDisabled={state.feedback.saveDisabled || hasJsonDrafts || invalidModel} jsonDraftCount={Object.keys(jsonDrafts).length} onShowJsonDraft={reviewJsonDraft}
      authoringDisabled={state.feedback.authoringDisabled || state.feedback.sessionExpired}
      onEditFlowName={() => setNameDraft(state.document.flowDefinition.name ?? "")} onSaveDraft={editor.save} onPublish={editor.publish} onShowIssues={() => setIssuesOpen(true)} onShowSource={() => setSourceOpen(true)} />
    <FlowNameDialog open={nameDraft !== null} value={nameDraft ?? ""} issues={nameDraft === (state.document.flowDefinition.name ?? "") ? issues : []} onValueChange={setNameDraft} onCancel={() => setNameDraft(null)} onSubmit={(event) => {
      event.preventDefault(); if (change((document) => editSource(document, (flowDefinition) => { flowDefinition.name = nameDraft ?? ""; }), "Couldn't change the flow name.")) setNameDraft(null);
    }} />
    <IssuesDrawer open={issuesOpen} onOpenChange={setIssuesOpen} flowDefinition={state.document.flowDefinition} issues={issues} onShow={show} />
    <SourceView open={sourceOpen} onOpenChange={setSourceOpen} flowDefinition={state.document.flowDefinition} catalog={catalog} readOnly={document.readOnly || !!state.pending || state.feedback.authoringDisabled || state.feedback.sessionExpired} onChange={editor.edit} onFeedback={reportFeedback} />
    <EditorToast feedback={state.feedback.toast} onDismiss={editor.dismissToast} onAction={toastAction} busy={!!state.pending || reloading} />
    <LeaveEditorDialog intent={departure?.kind ?? null} onCancel={() => setDeparture(null)} onConfirm={() => {
      const next = departure; setDeparture(null); if (next?.kind === "leave") onNavigate(next.href); else if (next) void reload();
    }} />
  </ActionFailureContext></JsonDraftContext>;
  return voiceSummaryTransport
    ? <VoiceSummariesProvider {...voiceSummaryTransport} opened={state.openedVoiceSummaries}>{content}</VoiceSummariesProvider>
    : content;
}
