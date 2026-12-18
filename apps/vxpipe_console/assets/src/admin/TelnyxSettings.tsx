import { LockKeyhole, Pencil, Plus, Trash2 } from "lucide-react";
import { useId, useState, type FormEvent, type ReactNode } from "react";
import { Button } from "./Button";
import { Tabs, TabsContent, TabsList, TabsTrigger } from "./components/ui/tabs";
import { credentialInputClass } from "./credentials/ApiKeyCredentialFields";
import type { SipChange, SipLogin } from "./sipCredentials";

export type SipSettings = {
  logins: SipLogin[];
  canEdit?: boolean;
  requiresTenant?: boolean;
  pending?: boolean;
  error?: string;
  onChange: (change: SipChange, done: () => void) => void;
};

type Props = { settings: SipSettings; onClose: () => void };
type View = { kind: "list" } | { kind: "edit"; login?: SipLogin } | { kind: "remove"; login: SipLogin };

export function TelnyxSettings({ settings, children, onClose }: Props & { children: ReactNode }) {
  const [tab, setTab] = useState("general");
  const [view, setView] = useState<View>({ kind: "list" });
  function changeTab(next: string) {
    if (!settings.pending) { setView({ kind: "list" }); setTab(next); }
  }
  return (
    <Tabs value={tab} onValueChange={changeTab} data-telnyx-settings="" tabIndex={-1} className="min-h-0 gap-0 outline-none!">
      <div className="shrink-0 border-b border-[var(--admin-row-line)] px-4 py-3 sm:px-6">
        <TabsList aria-label="Telnyx settings">
          <TabsTrigger value="general" className="flex-none px-3">General</TabsTrigger>
          <TabsTrigger value="sip" className="flex-none px-3">SIP credentials</TabsTrigger>
        </TabsList>
      </div>
      <TabsContent forceMount value="general" hidden={tab !== "general"} inert={tab !== "general"}
        className="flex min-h-0 flex-col data-[state=inactive]:hidden">
        {children}
      </TabsContent>
      <TabsContent value="sip" className="flex min-h-0 flex-col">
        <SipPanel settings={settings} onClose={onClose} view={view} setView={setView} />
      </TabsContent>
    </Tabs>
  );
}

function loginLabel(login: SipLogin) {
  return login.username ?? `Unavailable login (${login.id.slice(0, 8)})`;
}

function SipPanel({ settings: { logins, onChange, canEdit = true, requiresTenant, pending, error }, onClose, view, setView }: Props & {
  view: View; setView: (next: View) => void;
}) {
  const [message, setMessage] = useState("");
  function showList(status = "") {
    setView({ kind: "list" });
    setMessage(status);
  }

  if (view.kind === "edit") {
    const { login } = view;
    function save(rawUsername: string, password: string) {
      const username = rawUsername.trim();
      const length = new TextEncoder().encode(password).length;
      if (!/^[a-zA-Z0-9]{4,32}$/.test(username)) return "Use 4 to 32 letters or digits for the SIP username.";
      if (login && !length) return showList();
      if (length < 8 || length > 128)
        return "Enter a SIP password of 8 to 128 bytes.";
      if (logins.some(item => item.id !== login?.id && item.username === username))
        return "This SIP username is already saved.";
      onChange({ id: login?.id, username, password }, () => showList(`${username} saved.`));
    }
    return <SipLoginForm username={login?.username} onCancel={() => showList()}
      pending={pending} failure={error} onSave={save} />;
  }

  if (view.kind === "remove") {
    const { login } = view;
    const label = loginLabel(login);
    return <SipRemoval label={label} pending={pending} error={error} onCancel={() => showList()}
      onRemove={() => onChange({ id: login.id, remove: true }, () => showList(`${label} removed.`))} />;
  }

  const rows = logins.map((login): LoginRow => ({
    id: login.id,
    label: loginLabel(login),
    flows: login.flows,
    onEdit: canEdit && login.username ? () => setView({ kind: "edit", login }) : undefined,
    removal: !canEdit ? undefined : login.flows > 0 ? "in-use" : () => setView({ kind: "remove", login }),
  }));
  return <SipLoginList rows={rows} message={message} requiresTenant={requiresTenant} onClose={onClose}
    onAdd={canEdit && !requiresTenant ? () => setView({ kind: "edit" }) : undefined} />;
}

export function SipRemoval({ label, pending, error, onCancel, onRemove }: {
  label: string; pending?: boolean; error?: string; onCancel: () => void; onRemove: () => void;
}) {
  return <div className="connection-form">
    <div className="connection-body">
      <div>
        <h3 className="text-sm font-semibold">Remove {label}?</h3>
        <p className="connection-muted mt-2 text-sm">This removes the saved login from Vxpipe. The SIP connection in Telnyx stays active.</p>
      </div>
      {error && <p role="alert" className="connection-error text-sm">{error}</p>}
    </div>
    <footer className="connection-footer">
      <Button disabled={pending} variant="ghost" onClick={onCancel}>Cancel</Button>
      <Button variant="danger" disabled={pending} onClick={onRemove}>Remove credentials</Button>
    </footer>
  </div>;
}

type LoginRow = {
  id: string;
  label: string;
  flows: number;
  onEdit?: () => void;
  removal?: "in-use" | (() => void);
};

export function SipLoginList({ rows, onAdd, requiresTenant, message, onClose }: {
  rows: LoginRow[]; onAdd?: () => void; requiresTenant?: boolean; message?: string; onClose: () => void;
}) {
  const heading = useId();
  return <div className="connection-form">
    <div className="connection-body">
      <section aria-labelledby={heading}>
        <div className="flex flex-wrap items-center justify-between gap-3">
          <h3 id={heading} className="text-base font-semibold">Saved logins</h3>
          {onAdd && <Button onClick={onAdd}><Plus size={16} aria-hidden />Add credentials</Button>}
        </div>
        {rows.length === 0 ? <p className="mt-6 border-y border-[var(--admin-row-line)] py-6 text-sm">
          {requiresTenant ? "Save this tenant’s own Telnyx API key in General before adding SIP credentials." : "No SIP logins yet. Numbers without a login use Call Control."}
        </p> : <ul className="mt-5 divide-y divide-[var(--admin-row-line)] border-y border-[var(--admin-row-line)]">
          {rows.map(login => <li key={login.id} className="flex items-center gap-1 py-2 sm:gap-2">
            <p className="min-w-0 flex-1 text-sm wrap-anywhere">
              <span>{login.label}</span>{" "}
              <span className="connection-muted whitespace-nowrap">
                ({login.flows === 0 ? "unused" : login.flows === 1 ? "1 flow" : `${login.flows} flows`})
              </span>
            </p>
            {login.onEdit && <Button variant="ghost" className="shrink-0 px-2" aria-label={`Edit ${login.label}`}
              onClick={login.onEdit}><Pencil size={16} aria-hidden /><span className="hidden sm:inline">Edit</span></Button>}
            {login.removal && <Button variant="ghost" className="shrink-0 px-2" aria-label={`Remove ${login.label}`}
              disabled={login.removal === "in-use"} title={login.removal === "in-use" ? "Remove this login from its flows first" : "Remove credentials"}
              onClick={login.removal === "in-use" ? undefined : login.removal}><Trash2 size={16} aria-hidden /></Button>}
          </li>)}
        </ul>}
        {message && <p role="status" className="connection-success mt-3 text-sm">{message}</p>}
      </section>
      <p className="connection-hint flex items-start gap-2"><LockKeyhole className="mt-0.5 shrink-0" size={14} aria-hidden />
        SIP calls require TLS for signaling and SRTP for audio.</p>
    </div>
    <footer className="connection-footer"><Button variant="primary" onClick={onClose}>Done</Button></footer>
  </div>;
}

export function SipLoginForm({ username, onCancel, onSave, pending, failure }: {
  username?: string | null; onCancel: () => void; onSave: (username: string, password: string) => string | void;
  pending?: boolean; failure?: string;
}) {
  const editing = username !== undefined;
  const [error, setError] = useState("");
  const hint = useId();
  function submit(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    const data = new FormData(event.currentTarget);
    const problem = onSave(String(data.get("username")), String(data.get("password")));
    if (problem) setError(problem);
  }
  return <form className="connection-form" onSubmit={submit} onChange={() => setError("")} noValidate>
    <div className="connection-body">
      <div>
        <h3 className="text-sm font-semibold">{editing ? "Edit SIP credentials" : "Add SIP credentials"}</h3>
        <p className="connection-hint mt-2">Use the username and password from a Telnyx credential connection.</p>
      </div>
      <div className="connection-fields">
        <label className="connection-field">SIP username
          <input className={credentialInputClass} name="username" readOnly={editing} disabled={pending} defaultValue={username ?? ""} placeholder="Enter SIP username" autoComplete="off" autoCapitalize="none" spellCheck={false} maxLength={32} />
        </label>
        <label className="connection-field">SIP password
          <input className={credentialInputClass} name="password" disabled={pending} type="password" placeholder={editing ? "Keep saved password" : "Enter SIP password"}
            aria-describedby={hint} autoComplete="new-password" maxLength={128} />
        </label>
        <p id={hint} className="connection-hint">Vxpipe verifies this login with Telnyx and stores the password encrypted.</p>
      </div>
      {(error || failure) && <p role="alert" className="connection-error text-sm">{error || failure}</p>}
    </div>
    <footer className="connection-footer">
      <Button type="button" disabled={pending} variant="ghost" onClick={onCancel}>Cancel</Button>
      <Button type="submit" disabled={pending} variant="primary">{pending ? "Saving…" : "Save credentials"}</Button>
    </footer>
  </form>;
}
