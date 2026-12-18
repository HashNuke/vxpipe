import { useEffect, useRef, useState } from "react";
import { Plus } from "lucide-react";
import { Button } from "../Button";
import { Dialog, DialogContent, DialogDescription, DialogFooter, DialogHeader, DialogTitle, DialogTrigger } from "../components/ui/dialog";
import { Input } from "../components/ui/input";
import { VariableFieldRows } from "../VariableFieldRows";
import { fieldsFor, type Field, type Scope } from "../variableFields";
import { validFlow, type AccessKey, type AccessKeysClient, type VariableGrant } from "./accessKeysApi";

type Props = { item: AccessKey; api: AccessKeysClient; container: HTMLElement | null };
type Action = { kind: "remove" | "edit"; flow: string } | { kind: "add" } | { kind: "list" };

export function VariableAccess({ item, api, container }: Props) {
  if (!item.canManageVariables || !item.tenant || (item.kind !== "calls" && item.kind !== "full")) return null;
  return <VariableAccessDialog name={item.name}>
    {container && <GrantDialog item={item} tenant={item.tenant.key} api={api} container={container} />}
  </VariableAccessDialog>;
}

function VariableAccessDialog({ name, children }: { name: string; children: React.ReactNode }) {
  const [open, setOpen] = useState(false);
  return <Dialog open={open} onOpenChange={setOpen}>
    <DialogTrigger asChild><Button className="whitespace-nowrap" aria-label={"Variable access for " + name}>Variable access</Button></DialogTrigger>
    {open && children}
  </Dialog>;
}

function GrantDialog({ item, tenant, api, container }: Props & { tenant: string; container: HTMLElement }) {
  const [grants, setGrants] = useState<VariableGrant[]>();
  const [refresh, setRefresh] = useState(0);
  const [action, setAction] = useState<Action>({ kind: "list" });
  const [rows, setRows] = useState<Field[]>([]);
  const [flowId, setFlowId] = useState("");
  const [failure, setFailure] = useState<string>();
  const [loadFailed, setLoadFailed] = useState(false);
  const [notice, setNotice] = useState<string>();
  const [busy, setBusy] = useState(false);
  const saving = useRef<AbortController | null>(null);
  const { id } = item;
  useEffect(() => {
    const controller = new AbortController();
    const timer = window.setTimeout(() => controller.abort("timeout"), 15000);
    api.variableGrants(tenant, id, controller.signal).then(result => {
      if (!controller.signal.aborted) setGrants(result);
    }).catch(() => {
      if (!controller.signal.aborted || controller.signal.reason === "timeout") setLoadFailed(true);
    }).finally(() => window.clearTimeout(timer));
    return () => { controller.abort(); window.clearTimeout(timer); };
  }, [api, id, tenant, refresh]);
  useEffect(() => () => saving.current?.abort(), []);

  function go(next: Action, fields?: Scope) {
    setNotice(undefined);
    setFailure(undefined);
    setFlowId("");
    setRows(fields ? Object.entries(fields).flatMap(([section, names]) => names.map(name => ({ section, name }))) : [{ section: "", name: "" }]);
    setAction(next);
  }
  function reload() {
    go({ kind: "list" });
    setLoadFailed(false);
    setGrants(undefined);
    setRefresh(n => n + 1);
  }
  async function save() {
    if (action.kind === "list" || saving.current) return;
    const flow = action.kind === "add" ? flowId : action.flow;
    if (!validFlow(flow)) return setFailure("Enter the numeric flow ID.");
    if (action.kind === "add" && grants?.some(grant => grant.flow === flow)) {
      return setFailure("This flow already has access. Edit it from the list.");
    }
    const fields = action.kind === "remove" ? {} : fieldsFor(rows);
    if (!fields) return setFailure("Enter a unique section and field pair on each row.");
    const controller = new AbortController();
    saving.current = controller;
    setBusy(true);
    setFailure(undefined);
    const timer = window.setTimeout(() => controller.abort("timeout"), 15000);
    try {
      await api.setVariableGrant(tenant, id, flow, fields, controller.signal);
      if (controller.signal.aborted) throw new Error();
      reload();
      setNotice(action.kind === "remove" ? "Access removed." : "Access saved.");
    } catch {
      if (!controller.signal.aborted || controller.signal.reason === "timeout") {
        reload();
        setFailure("Could not confirm the change. Check the current access before editing again.");
      }
    } finally {
      window.clearTimeout(timer);
      saving.current = null;
      setBusy(false);
    }
  }

  return <VariableGrantsView
    container={container}
    keyName={item.name}
    tenantName={item.tenant?.name}
    action={action}
    busy={busy}
    failure={failure}
    notice={notice}
    grants={grants}
    loadFailed={loadFailed}
    flowId={flowId}
    rows={rows}
    onFlowId={setFlowId}
    onRows={setRows}
    onAction={go}
    onRetry={reload}
    onSave={save}
  />;
}

function VariableGrantsView({
  container, keyName, tenantName, action, busy, failure, notice, grants, loadFailed,
  flowId, rows, onFlowId, onRows, onAction, onRetry, onSave,
}: {
  container: HTMLElement;
  keyName: string;
  tenantName?: string;
  action: Action;
  busy: boolean;
  failure?: string;
  notice?: string;
  grants?: VariableGrant[];
  loadFailed: boolean;
  flowId: string;
  rows: Field[];
  onFlowId: (flow: string) => void;
  onRows: (fields: Field[]) => void;
  onAction: (next: Action, fields?: Scope) => void;
  onRetry: () => void;
  onSave: () => void;
}) {
  const heading = useRef<HTMLHeadingElement>(null);
  useEffect(() => { heading.current?.focus(); }, [action]);

  return <DialogContent container={container} className="max-h-[90dvh] grid-cols-[minmax(0,1fr)] overflow-y-auto text-sm"
    showCloseButton={!busy} onInteractOutside={event => { if (busy) event.preventDefault(); }} onEscapeKeyDown={event => { if (busy) event.preventDefault(); }}>
    <DialogHeader className="pr-5 text-left">
      <DialogTitle ref={heading} tabIndex={-1} className="outline-none">
        {action.kind === "list" ? "Variable access" : action.kind === "add" ? "Add flow" :
          action.kind === "edit" ? "Edit flow " + action.flow : "Remove access to flow " + action.flow + "?"}
      </DialogTitle>
      <DialogDescription className="[overflow-wrap:anywhere]">
        {action.kind === "remove" ? <>The key <strong>{keyName}</strong> will lose access to update variables for this flow in {tenantName}.</>
          : <>The key <strong>{keyName}</strong> can update these fields in {tenantName} without notifying the agent.</>}
      </DialogDescription>
    </DialogHeader>
    {failure && <p role="alert" className="text-[var(--admin-red)]">{failure}</p>}
    {notice && <p role="status">{notice}</p>}
    {action.kind === "list" && (!grants ? loadFailed
      ? <><p role="alert">Could not load variable access.</p><Button onClick={onRetry}>Try again</Button></> : <p role="status">Loading permissions…</p> : <>
      {!grants.length ? <p className="border-y py-4">This key cannot update any variables yet.</p> :
        <ul className="divide-y border-y">{grants.map(grant => <li key={grant.flow} className="space-y-2 py-3">
          <div className="flex flex-wrap items-center justify-between gap-2">
            <h3 className="font-medium">Flow {grant.flow}</h3>
            <div className="flex gap-2">
              <Button aria-label={"Edit flow " + grant.flow} onClick={() => onAction({ kind: "edit", flow: grant.flow }, grant.fields)}>Edit</Button>
              <Button variant="danger" aria-label={"Remove flow " + grant.flow} onClick={() => onAction({ kind: "remove", flow: grant.flow })}>Remove</Button>
            </div>
          </div>
          <dl>{Object.entries(grant.fields).map(([section, names]) =>
            <div key={section} className="grid grid-cols-2 gap-3 [overflow-wrap:anywhere]">
              <dt className="text-[var(--admin-muted)]">{section}</dt>
              <dd>{names.map((name, i) => <div key={i}>{name}</div>)}</dd>
            </div>)}</dl>
        </li>)}</ul>}
      <DialogFooter><Button variant="primary" onClick={() => onAction({kind: "add"})}><Plus size={16} aria-hidden />Add flow</Button></DialogFooter>
    </>)}
    {action.kind !== "list" && <form className="grid min-w-0 gap-4" noValidate onSubmit={event => { event.preventDefault(); onSave(); }}>
      {action.kind === "add" && <div className="grid gap-1">
        <label className="grid gap-1 font-medium">Flow ID
          <Input required inputMode="numeric" maxLength={19} autoComplete="off" disabled={busy} value={flowId} onChange={event => onFlowId(event.target.value)} />
        </label>
        <p className="text-[var(--admin-muted)]">Find the number after /flows/ in the flow editor address.</p>
      </div>}
      {action.kind !== "remove" && <VariableFieldRows busy={busy} rows={rows} setRows={onRows} sample={{section: "customer", name: "tier"}}
        legend="Fields this key can update" hint="Use exact names from the flow editor. Only a data request response can set its success field." />}
      <DialogFooter>
        <Button type="button" disabled={busy} onClick={() => onAction({kind: "list"})}>Cancel</Button>
        <Button variant={action.kind === "remove" ? "danger" : "primary"} type="submit" disabled={busy}>
          {busy ? "Saving…" : action.kind === "remove" ? "Remove access" : "Save access"}
        </Button>
      </DialogFooter>
    </form>}
  </DialogContent>;
}
