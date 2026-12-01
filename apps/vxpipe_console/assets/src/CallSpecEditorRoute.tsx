import { useCallback, useEffect, useMemo, useRef, useState, useSyncExternalStore } from "react";
import { Link, useBlocker, useNavigate, useParams, useSearchParams } from "react-router";
import { VoiceCatalogContext } from "./admin/voiceCatalog";
import { createVoiceCatalogClient } from "./admin/callSpecEditor/voice-catalog-api";
import { createModelCatalogClient } from "./admin/callSpecEditor/model-catalog-client";
import { ModelCatalogClientContext } from "./admin/callSpecEditor/model-catalog-context";
import { createEditorApi, EditorReadError, type EditorFetch } from "./admin/callSpecEditor/editor-api";
import { VoiceSummariesProvider } from "./admin/callSpecEditor/voice-summary-context";
import { EditorPageState } from "./admin/callSpecEditor/editor-page-state";
import type { EditorSnapshot, SavedRevision } from "./admin/callSpecEditor/editor-state";
import { EditorTheme } from "./admin/callSpecEditor/EditorTheme";
import { CallSpecEditor } from "./admin/callSpecEditor/flow-editor";
import type { EditorLookups } from "./admin/callSpecEditor/inspectorTypes";
import { LeaveEditorDialog } from "./admin/callSpecEditor/leave-editor-dialog";
import { NewCallSpec } from "./admin/callSpecEditor/new-call-spec";

const defaultFetch: EditorFetch = (input, init) => window.fetch(input, init);
type Page = { status: "loading" } | { status: "error"; resource: "spec" | "catalog"; expired: boolean } |
  { status: "new"; lookups: EditorLookups; key: string } |
  { status: "ready"; snapshot: EditorSnapshot; lookups: EditorLookups; key: string };

export function CallSpecEditorRoute({ csrfToken, fetchImpl = defaultFetch }: { csrfToken: string; fetchImpl?: EditorFetch }) {
  const { tenantKey = "", callSpecId = "" } = useParams();
  const [query] = useSearchParams();
  const revisionQuery = query.get("revision");
  const navigate = useNavigate();
  const api = useMemo(() => createEditorApi(tenantKey, csrfToken, fetchImpl), [tenantKey, csrfToken, fetchImpl]);
  const models = useMemo(() => createModelCatalogClient(tenantKey, fetchImpl), [tenantKey, fetchImpl]);
  useEffect(() => () => models.close(), [models]);
  const base = `/admin/tenants/${encodeURIComponent(tenantKey)}`;
  const backHref = `${base}/call-specs`;
  const [page, setPage] = useState<Page>({ status: "loading" });
  const editorKey = page.status === "ready" || page.status === "new" ? page.key : undefined;
  const voices = useMemo(() => createVoiceCatalogClient(tenantKey, fetchImpl, csrfToken), [editorKey, tenantKey, fetchImpl, csrfToken]);
  const catalog = useSyncExternalStore(models.subscribe, models.getSnapshot);
  useEffect(() => {
    if (page.status === "ready" || page.status === "new") {
      const controller = new AbortController();
      void models.loadSelections(page.status === "ready" ? page.snapshot.document.source : undefined, controller.signal);
      return () => controller.abort();
    }
  }, [page, models]);
  const [attempt, setAttempt] = useState(0);
  const guarded = useRef(false);
  const proceeding = useRef(false);
  const allowed = useRef<string | undefined>(undefined);
  const created = useRef<string | undefined>(undefined);
  const blocker = useBlocker(({ nextLocation }) => {
    if (nextLocation.pathname === allowed.current) { allowed.current = undefined; return false; }
    return guarded.current;
  });
  useEffect(() => { if (blocker.state === "blocked") proceeding.current = false; }, [blocker.state]);
  const onGuardChange = useCallback((value: boolean) => { guarded.current = value; }, []);
  const approvedNavigate = useCallback((href: string) => { allowed.current = href; void navigate(href); }, [navigate]);
  const onSaved = useCallback((saved: SavedRevision) => {
    if (callSpecId !== "new") return;
    created.current = saved.callSpecId;
    const href = `${backHref}/${encodeURIComponent(saved.callSpecId)}`;
    allowed.current = href;
    void navigate(href, { replace: true });
  }, [backHref, callSpecId, navigate]);
  useEffect(() => {
    // Replacing /new after a save preserves the editor instance and edits made during that save.
    if (created.current === callSpecId && revisionQuery === null) { created.current = undefined; return; }
    const controller = new AbortController();
    const load = async () => {
      setPage({ status: "loading" });
      try {
        const lookups = await api.lookups(controller.signal);
        const requested = revisionQuery === null ? undefined : Number(revisionQuery);
        if (requested !== undefined && (!/^[1-9]\d*$/.test(revisionQuery!) || !Number.isSafeInteger(requested) || requested > 2147483647)) throw new Error("Invalid revision");
        const key = `${tenantKey}/${callSpecId}/${revisionQuery ?? "latest"}/${attempt}`;
        if (callSpecId === "new") {
          if (!controller.signal.aborted) setPage({ status: "new", lookups, key });
        } else {
          const snapshot = await api.read(callSpecId, controller.signal, requested);
          if (!controller.signal.aborted) setPage({ status: "ready", snapshot, lookups, key });
        }
      } catch (error) {
        if (!controller.signal.aborted) setPage({ status: "error", resource: "spec", expired: error instanceof EditorReadError && error.status === 401 });
      }
    };
    void load();
    return () => controller.abort();
  }, [api, tenantKey, callSpecId, revisionQuery, attempt]);
  const reload = useCallback((signal: AbortSignal) => api.read(created.current ?? callSpecId, signal), [api, callSpecId]);
  const phoneNumbers = useCallback((service: string, search: string, page: string | null, signal: AbortSignal) => api.phoneNumbers(service, search, page, signal, created.current ?? callSpecId), [api, callSpecId]);
  return <EditorTheme><VoiceCatalogContext value={voices}><ModelCatalogClientContext value={models}>
    {page.status === "new" ? <NewCallSpec key={page.key} catalog={{}} modelClient={models} services={page.lookups.telephonyServices} servicesHref={`${base}/services`}
      onCancel={() => approvedNavigate(backHref)} onCreate={(document) => setPage({ ...page, status: "ready", snapshot: { document } })} /> : page.status === "ready" ? <>
      <VoiceSummariesProvider tenant={tenantKey} callSpecId={page.snapshot.saved?.callSpecId} revision={page.snapshot.saved?.revision} fetchImpl={fetchImpl}>
      <CallSpecEditor noticeAction={revisionQuery !== null ? <Link className="underline" to={`${backHref}/${encodeURIComponent(callSpecId)}`}>Continue editing latest revision</Link> : undefined} key={page.key} snapshot={page.snapshot} catalog={catalog} lookups={{ ...page.lookups, phoneNumbers }} execute={api.execute}
        backHref={backHref} servicesHref={`${base}/services`} onNavigate={approvedNavigate} onReload={reload} onGuardChange={onGuardChange} onSaved={onSaved} />
      </VoiceSummariesProvider>
    </> : page.status === "error" && page.expired ? <main className="min-h-dvh bg-background p-6"><h1>Your session expired</h1><a className="underline" href="/auth/login">Sign in to open the editor</a></main> :
      <EditorPageState status={page.status} resource={page.status === "error" ? page.resource : undefined} backHref={backHref} onRetry={() => setAttempt((value) => value + 1)} />}
    <LeaveEditorDialog intent={blocker.state === "blocked" ? "leave" : null} onCancel={() => { if (blocker.state === "blocked" && !proceeding.current) blocker.reset(); }} onConfirm={() => { if (blocker.state === "blocked") { proceeding.current = true; blocker.proceed(); } }} />
  </ModelCatalogClientContext></VoiceCatalogContext></EditorTheme>;
}
