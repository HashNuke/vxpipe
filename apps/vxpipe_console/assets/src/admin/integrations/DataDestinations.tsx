import { useEffect, useRef, useState } from "react";
import { Plus, Webhook } from "lucide-react";
import { Button } from "../Button";
import { Dialog, DialogContent, DialogDescription, DialogFooter, DialogHeader, DialogTitle, DialogTrigger } from "../components/ui/dialog";
import { DataDestinationForm, IssuedSecret } from "./DataDestinationForm";
import { applyChange, DestinationError, listDestinations, type Access, type Change, type Credentials, type Destination, type Operation } from "./dataDestinationsApi";

const operations = {
  rotate: {
    title: "Rotate credentials", confirm: "Confirm rotation",
    description: "The current callback token stops working immediately. Update the receiver with both new credentials. Webhooks also use the previous signing key until you retire it or rotate again.",
  },
  "retire-previous": {
    title: "Retire previous key", confirm: "Confirm retirement",
    description: "Only the current key will sign new deliveries. Check that the receiver verifies the new signature first.",
  },
  disable: {
    title: "Disable destination", confirm: "Confirm disable",
    description: "This permanently disables the destination. Active requests lose access and flows that use it will need a new destination.",
  },
} satisfies Record<Operation, { title: string; confirm: string; description: string }>;

type Page = { view: "list" | "create" } | { view: "manage"; destination: Destination } |
  { view: "confirm"; destination: Destination; action: Operation } |
  { view: "issued"; url: string; credentials: Credentials };

export function DataDestinations(access: Access) {
  const [open, setOpen] = useState(false);
  const [container, setContainer] = useState<HTMLElement | null>(null);
  return <section ref={setContainer} className="service-directory-group pt-7" aria-label="Data requests">
    <h2>Data requests</h2>
    <div className="service-directory-list">
      <article className="service-directory-row">
        <Webhook className="size-10" aria-hidden />
        <div className="service-directory-name"><h3>Webhook destinations</h3><p>Choose where agents can request data and which fields each receiver can update.</p></div>
        <Dialog open={open} onOpenChange={setOpen}>
          <DialogTrigger asChild><Button>Manage destinations</Button></DialogTrigger>
          {open && container && <DestinationDialog container={container} {...access} close={() => setOpen(false)} />}
        </Dialog>
      </article>
    </div>
  </section>;
}

function DestinationDialog({ tenant, csrf, expired, fetchImpl, container, close }: Access & { container: HTMLElement; close: () => void }) {
  const [page, setPage] = useState<Page>({ view: "list" });
  const [items, setItems] = useState<Destination[]>();
  const [reload, setReload] = useState(0);
  const [failure, setFailure] = useState<string>();
  const [notice, setNotice] = useState<string>();
  const [busy, setBusy] = useState(false);
  const saving = useRef<AbortController | null>(null);
  const title = useRef<HTMLHeadingElement>(null);

  useEffect(() => {
    const controller = new AbortController();
    const timer = window.setTimeout(() => controller.abort("timeout"), 15000);
    listDestinations({ tenant, csrf, expired, fetchImpl }, controller.signal).then(result => {
      if (!controller.signal.aborted) setItems(result);
    }).catch(error => {
      if (!controller.signal.aborted || controller.signal.reason === "timeout") {
        setFailure(error instanceof DestinationError ? error.message : "Could not load destinations.");
      }
    }).finally(() => window.clearTimeout(timer));
    return () => { window.clearTimeout(timer); controller.abort(); };
  }, [tenant, csrf, expired, fetchImpl, reload]);
  useEffect(() => () => saving.current?.abort(), []);
  useEffect(() => { title.current?.focus(); }, [page]);

  function go(next: Page) {
    setFailure(undefined);
    setNotice(undefined);
    setPage(next);
  }
  function refresh() {
    go({ view: "list" });
    setItems(undefined);
    setReload(current => current + 1);
  }
  async function save(change: Change) {
    if (saving.current) return;
    const controller = new AbortController();
    saving.current = controller;
    const timer = window.setTimeout(() => controller.abort("timeout"), 15000);
    setBusy(true);
    setFailure(undefined);
    try {
      const credentials = await applyChange({ tenant, csrf, expired, fetchImpl }, change, controller.signal);
      if (controller.signal.aborted) throw new Error();
      if (credentials) {
        go({ view: "issued", url: change.action === "create" ? change.url : change.destination.url, credentials });
      } else {
        refresh();
        setNotice(change.action === "disable" ? "Destination disabled." : "Previous signing key retired.");
      }
    } catch (error) {
      if (!controller.signal.aborted || controller.signal.reason === "timeout") {
        setFailure(error instanceof DestinationError ? error.message : "Could not confirm the change. Reopen the list to check it. Rotate credentials if you missed the new values.");
      }
    } finally {
      window.clearTimeout(timer);
      saving.current = null;
      setBusy(false);
    }
  }

  const locked = busy || page.view === "issued";
  const operation = page.view === "confirm" ? operations[page.action] : undefined;
  const heading = page.view === "list" ? "Data request destinations" : page.view === "create" ? "Add destination" :
    page.view === "issued" ? "Save your credentials" : operation?.title ?? "Manage destination";
  const description = page.view === "list" ? "Approve webhook URLs for this tenant’s flow editor." :
    page.view === "create" ? "The receiver can see caller details, caller messages and the variables the requesting agent can read." :
    page.view === "issued" ? "Store both values securely. You can only see them once." :
    operation?.description ?? "Review the fields this destination can update and manage its credentials.";

  return <DialogContent container={container} className="max-h-[90dvh] grid-cols-[minmax(0,1fr)] overflow-y-auto" showCloseButton={!locked}
    onEscapeKeyDown={event => { if (locked) event.preventDefault(); }}
    onInteractOutside={event => { if (locked) event.preventDefault(); }}>
    <DialogHeader className="pr-5 text-left">
      <DialogTitle ref={title} tabIndex={-1} className="outline-none">{heading}</DialogTitle>
      <DialogDescription>{description}</DialogDescription>
    </DialogHeader>
    {failure && <p role="alert" className="text-sm text-[var(--admin-red)]">{failure}</p>}
    {notice && <p role="status" className="text-sm">{notice}</p>}
    {page.view === "list" && (!items
      ? failure ? <Button onClick={refresh}>Try again</Button> : <p role="status" className="text-sm">Loading destinations…</p>
      : <>
        {items.length > 0 ? <ul className="divide-y border-y">{items.map(destination => <li key={destination.id} className="flex items-center justify-between gap-3 py-3">
          <div className="min-w-0 text-sm">
            <p className="font-medium [overflow-wrap:anywhere]">{destination.url}</p>
            <p className="text-[var(--admin-muted)] [overflow-wrap:anywhere]">{Object.keys(destination.fields).join(", ")}</p>
          </div>
          <Button className="shrink-0" onClick={() => go({ view: "manage", destination })}>Manage</Button>
        </li>)}</ul> : <p className="border-y py-4 text-sm">No destinations yet.</p>}
        <DialogFooter><Button variant="primary" onClick={() => go({ view: "create" })}><Plus size={16} aria-hidden />Add destination</Button></DialogFooter>
      </>)}
    {page.view === "create" && <DataDestinationForm busy={busy} create={save} cancel={() => go({ view: "list" })} />}
    {page.view === "issued" && <>
      <p className="text-sm font-medium [overflow-wrap:anywhere]">{page.url}</p>
      <IssuedSecret label="Signing key" value={page.credentials.signing_key} hint="Verify incoming webhooks with this key." />
      <IssuedSecret label="Callback token" value={page.credentials.callback_token} hint="Use this bearer token to send the result back to the call." />
      <DialogFooter><Button variant="primary" onClick={close}>Done</Button></DialogFooter>
    </>}
    {page.view === "manage" && <>
      <p className="text-sm font-medium [overflow-wrap:anywhere]">{page.destination.url}</p>
      <dl className="divide-y border-y text-sm">{Object.entries(page.destination.fields).map(([section, names]) =>
        <div key={section} className="grid grid-cols-2 gap-3 py-2 [overflow-wrap:anywhere]"><dt className="font-medium">{section}</dt>
          <dd>{names.map(name => <div key={name}>{name}</div>)}</dd></div>)}</dl>
      <div className="flex flex-wrap gap-2">{(Object.keys(operations) as Operation[]).map(action =>
        <Button key={action} variant={action === "disable" ? "danger" : "default"} onClick={() => go({ view: "confirm", action, destination: page.destination })}>{operations[action].title}</Button>)}</div>
      <DialogFooter><Button onClick={() => go({ view: "list" })}>Back</Button></DialogFooter>
    </>}
    {page.view === "confirm" && <>
      <p className="text-sm font-medium [overflow-wrap:anywhere]">{page.destination.url}</p>
      <DialogFooter>
        <Button disabled={busy} onClick={() => go({ view: "manage", destination: page.destination })}>Cancel</Button>
        <Button variant={page.action === "disable" ? "danger" : "primary"} disabled={busy} onClick={() => save({ action: page.action, destination: page.destination })}>
          {busy ? "Saving…" : operations[page.action].confirm}
        </Button>
      </DialogFooter>
    </>}
  </DialogContent>;
}
