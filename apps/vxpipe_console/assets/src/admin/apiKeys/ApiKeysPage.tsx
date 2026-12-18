import { VariableAccess } from "./VariableAccess";
import { useEffect, useState } from "react";
import { Check, ChevronRight, Plus, Search } from "lucide-react";
import { Button } from "../Button";
import { CopyButton } from "../CopyButton";
import { Pagination } from "../Pagination";
import { DirectorySkeleton } from "../navigation/TenantDirectoryView";
import { formatAdminRelativeTime } from "../formatAdminRelativeTime";
import { Tooltip, TooltipContent, TooltipProvider, TooltipTrigger } from "../components/ui/tooltip";
import { ApiKeyTenantPicker } from "./ApiKeyTenantPicker";
import { keyLabels, type AccessKey, type AccessKeysClient, type KeyKind, type KeyPage, type KeyTenant } from "./accessKeysApi";

function useApiKeys({ api, initialCreating = false, initialKind = "calls", authority, onCreatingChange }: {
  api: AccessKeysClient; authority?: unknown; initialCreating?: boolean; initialKind?: KeyKind; onCreatingChange?: (value: boolean) => void;
}) {
  const [container, setContainer] = useState<HTMLElement | null>(null);
  const [creating, setCreating] = useState(initialCreating);
  const [query, setQuery] = useState("");
  const [page, setPage] = useState(1);
  const [revision, setRevision] = useState(0);
  const [result, setResult] = useState<KeyPage>();
  const [failed, setFailed] = useState(false);
  const [name, setName] = useState("Application");
  const [kind, setKind] = useState<KeyKind>(initialKind);
  const [tenant, setTenant] = useState<KeyTenant | null>(null);
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState<string>();
  const [reveal, setReveal] = useState<{ key: AccessKey; secret: string }>();
  const [confirm, setConfirm] = useState<string>();
  useEffect(() => { setReveal(undefined); setTenant(null); }, [authority]);
  useEffect(() => {
    const controller = new AbortController();
    setResult(undefined); setFailed(false);
    const timer = setTimeout(() => api.list(query, page, controller.signal).then(data => {
      if (!controller.signal.aborted) setResult(data);
    }).catch(() => { if (!controller.signal.aborted) setFailed(true); }), query ? 200 : 0);
    return () => { clearTimeout(timer); controller.abort(); };
  }, [api, query, page, revision, authority]);
  const effectiveKind = result?.kinds.includes(kind) ? kind : result?.kinds[0];
  const showForm = creating && !reveal && !!result?.kinds.length;
  function changeCreating(value: boolean) {
    setCreating(value); setError(undefined); setTenant(null); setReveal(undefined);
    onCreatingChange?.(value);
  }
  async function create(event: React.FormEvent) {
    event.preventDefault();
    if (!effectiveKind || busy || !name.trim() || (effectiveKind !== "platform" && !tenant)) return;
    setBusy(true); setError(undefined);
    try {
      const issued = await api.create(name.trim(), effectiveKind, effectiveKind === "platform" ? null : tenant!.key);
      setReveal(issued); setRevision(value => value + 1);
    } catch { setError("The API key could not be created. Please try again."); }
    finally { setBusy(false); }
  }
  async function revoke(id: string) {
    setBusy(true); setError(undefined);
    try { await api.revoke(id); setConfirm(undefined); setRevision(value => value + 1); }
    catch { setError("The API key could not be revoked. Please try again."); }
    finally { setBusy(false); }
  }

  return {
    result, showForm, busy, error, reveal, failed, name, effectiveKind, query, page, confirm,
    showCreate: !creating && !reveal && !!result?.kinds.length,
    creationDenied: creating && !result?.kinds.length,
    createDisabled: busy || !name.trim() || (effectiveKind !== "platform" && !tenant),
    tenantPicker: showForm && effectiveKind && effectiveKind !== "platform"
      ? <ApiKeyTenantPicker api={api} kind={effectiveKind} selected={tenant} onSelect={setTenant} disabled={busy} />
      : null,
    variableAccess: (item: AccessKey) => <VariableAccess item={item} api={api} container={container} />,
    setContainer, changeCreating, create, setName, revoke, setConfirm,
    onKind: (next: KeyKind) => { setKind(next); setTenant(null); },
    onSearch: (value: string) => { setQuery(value); setPage(1); },
    onPrevious: () => setPage(p => p - 1),
    onNext: () => setPage(p => p + 1),
  };
}

export function ApiKeysPage(props: Parameters<typeof useApiKeys>[0]) {
  const view = useApiKeys(props);
  return <ApiKeysView {...view} />;
}

export function ApiKeysView({
  result, showForm, busy, error, reveal, failed, name, effectiveKind, query, page, confirm,
  showCreate, creationDenied, createDisabled, tenantPicker, variableAccess, setContainer,
  changeCreating, create, setName, revoke, setConfirm, onKind, onSearch, onPrevious, onNext,
}: ReturnType<typeof useApiKeys>) {
  return <main ref={setContainer} className="tenant-setup">
    {showForm ? <nav aria-label="Breadcrumb" className="navigation-context"><button disabled={busy} onClick={() => changeCreating(false)}>API Keys</button><ChevronRight size={14} aria-hidden /><span aria-current="page">New API Key</span></nav> : null}
    <header className="setup-section-heading"><h1>{showForm ? "New API Key" : "API Keys"}</h1>
      {showCreate ? <Button onClick={() => changeCreating(true)}><Plus size={16} aria-hidden />Create API key</Button> : null}
    </header>
    {error ? <p role="alert" className="setup-error">{error}</p> : null}
    {reveal ? <KeyReveal value={reveal} onDone={() => changeCreating(false)} /> : null}
    {failed ? <p role="alert">API keys could not be loaded.</p> : !result ? <DirectorySkeleton label="Loading API keys" /> : showForm ? <form onSubmit={event => void create(event)} className="max-w-xl space-y-5">
      <label className="grid gap-2 text-sm sm:grid-cols-[110px_minmax(0,1fr)] sm:items-center"><span>Name</span><input value={name} onChange={event => setName(event.target.value)} disabled={busy} required maxLength={256} className="h-10 min-w-0 rounded-md border border-[var(--admin-line)] bg-[var(--admin-panel)] px-3" /></label>
      <label className="grid gap-2 text-sm sm:grid-cols-[110px_minmax(0,1fr)] sm:items-center"><span>Access type</span><select value={effectiveKind} disabled={busy} onChange={event => onKind(event.target.value as KeyKind)} className="h-10 min-w-0 rounded-md border border-[var(--admin-line)] bg-[var(--admin-panel)] pl-3 pr-9">
        {result.kinds.map(item => <option key={item} value={item}>{keyLabels[item]}</option>)}
      </select></label>
      {tenantPicker ? <div className="grid gap-2 text-sm sm:grid-cols-[110px_minmax(0,1fr)] sm:items-center"><span>Tenant</span>{tenantPicker}</div> : <p className="text-sm text-[var(--admin-muted)]">Access to the platform and all tenants.</p>}
      <div className="flex justify-end gap-2"><Button type="button" disabled={busy} onClick={() => changeCreating(false)}>Cancel</Button><Button className="setup-primary" type="submit" disabled={createDisabled}>{busy ? "Creating…" : "Create API key"}</Button></div>
    </form> : !reveal ? <>
      {creationDenied ? <p className="mb-5 text-sm text-[var(--admin-muted)]">Your permissions do not allow creating API keys.</p> : null}
      <label className="navigation-filter mb-6"><Search size={16} aria-hidden /><input aria-label="Search API keys" placeholder="Search keys or tenants" value={query} onChange={event => onSearch(event.target.value)} maxLength={120} /></label>
      {result.keys.length ? <div className="setup-api-key-table-wrap relative"><table aria-label="API keys" className="setup-api-key-table" style={{ minWidth: "48rem" }}>
        <thead><tr><th scope="col">Name</th><th scope="col">API key</th><th scope="col">Type</th><th scope="col">Tenant</th><th scope="col">Created</th><th scope="col"><span className="sr-only">Actions</span></th></tr></thead>
        <tbody>{result.keys.map(item => <tr key={item.id}><td>{item.name}</td><td><code>{item.lastFour ? "••••••••" + item.lastFour : "—"}</code></td><td>{keyLabels[item.kind]}</td><td>{item.tenant?.name ?? "All tenants"}</td><td><CreatedTime value={item.createdAt} /></td><td>
          <div className="flex flex-wrap justify-end gap-2">
          {confirm !== item.id && variableAccess(item)}
          {item.canRevoke ? confirm === item.id ? <div className="flex gap-2"><Button disabled={busy} onClick={() => void revoke(item.id)}>Confirm revoke</Button><Button disabled={busy} onClick={() => setConfirm(undefined)}>Cancel</Button></div> : <Button disabled={busy} aria-label={`Revoke ${item.name}`} onClick={() => setConfirm(item.id)}>Revoke</Button> : null}
          </div>
        </td></tr>)}</tbody>
      </table></div> : <p className="text-sm text-[var(--admin-muted)]">{query ? "No API keys match your search." : "No API keys yet."}</p>}
      {page > 1 || result.hasNext ? <Pagination ariaLabel="API key pages" pagination={{ label: `Page ${page}`, hasPrevious: page > 1, hasNext: result.hasNext }} onPrevious={onPrevious} onNext={onNext} /> : null}
    </> : null}
  </main>;
}
function KeyReveal({ value, onDone }: { value: { key: AccessKey; secret: string }; onDone: () => void }) {
  return <section className="setup-key-created min-w-0 max-w-xl" aria-label="API key created"><h2><Check size={18} className="shrink-0" aria-hidden /><span className="min-w-0 wrap-anywhere">API key created for {value.key.name}</span></h2>
    <p className="mt-2">Copy this key now. It will not be shown again.</p>
    <label className="setup-key-name">API key<input readOnly autoComplete="off" value={value.secret} onFocus={event => event.target.select()} /></label>
    <div className="flex flex-wrap gap-2"><CopyButton value={value.secret} label="Copy API key" errorMessage="Copy failed. Select the key and copy it manually." /><Button variant="ghost" onClick={onDone}>Done</Button></div>
  </section>;
}
function CreatedTime({ value }: { value: string }) {
  const relative = formatAdminRelativeTime(value);
  return <TooltipProvider><Tooltip><TooltipTrigger asChild><time tabIndex={0} dateTime={value}>{relative === "just now" ? "few seconds ago" : relative}</time></TooltipTrigger><TooltipContent className="setup-service-tooltip">{new Date(value).toUTCString().replace("GMT", "UTC")}</TooltipContent></Tooltip></TooltipProvider>;
}
