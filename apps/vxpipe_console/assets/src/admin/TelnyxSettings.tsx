import { LockKeyhole, Pencil, Plus, Trash2 } from "lucide-react";
import { useId, useState, type FormEvent, type ReactNode } from "react";
import { Button } from "./Button";
import { Tabs, TabsContent, TabsList, TabsTrigger } from "./components/ui/tabs";
import { credentialInputClass } from "./credentials/ApiKeyCredentialFields";
import type { SipChange, SipLogin } from "./sipCredentials";

type SipSettings = {
  initial?: "saved" | "empty" | "add";
  logins: SipLogin[];
  preview?: boolean;
  canEdit?: boolean;
  requiresTenant?: boolean;
  pending?: boolean;
  error?: string;
  onChange: (change: SipChange, done: () => void) => void;
};

type Props = { settings: SipSettings; onClose: () => void };
type View = { kind: "list" } | { kind: "edit"; login?: SipLogin } | { kind: "remove"; login: SipLogin };

export function TelnyxSettings({ settings, children, onClose }: Props & { children: ReactNode }) {
  const [tab, setTab] = useState(settings.initial ? "sip" : "general");
  const [view, setView] = useState<View>({ kind: settings.initial === "add" ? "edit" : "list" });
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

function SipPanel({ settings: { logins, onChange, canEdit = true, requiresTenant, pending, preview, error }, onClose, view, setView }: Props & {
  view: View; setView: (next: View) => void;
}) {
  const [message, setMessage] = useState("");
  const heading = useId();
  function showList(status = "") {
    setView({ kind: "list" });
    setMessage(status);
  }

  if (view.kind === "edit") {
    return <LoginForm login={view.login} logins={logins} onCancel={() => showList()}
      pending={pending} preview={preview} failure={error}
      onSave={change => onChange(change, () => showList(`${change.username} saved.`))} />;
  }

  if (view.kind === "remove") {
    const { login } = view;
    return <div className="connection-form">
      <div className="connection-body">
        <div>
          <h3 className="text-sm font-semibold">Remove {loginLabel(login)}?</h3>
          <p className="connection-muted mt-2 text-sm">This removes the saved login from Vxpipe. The SIP connection in Telnyx stays active.</p>
        </div>
        {error && <p role="alert" className="connection-error text-sm">{error}</p>}
      </div>
      <footer className="connection-footer">
        <Button disabled={pending} variant="ghost" onClick={() => showList()}>Cancel</Button>
        <Button variant="danger" disabled={pending} onClick={() =>
          onChange({ id: login.id, remove: true }, () => showList(`${loginLabel(login)} removed.`))
        }>Remove credentials</Button>
      </footer>
    </div>;
  }

  return <div className="connection-form">
    <div className="connection-body">
      <section aria-labelledby={heading}>
        <div className="flex flex-wrap items-center justify-between gap-3">
          <h3 id={heading} className="text-base font-semibold">Saved logins</h3>
          {canEdit && !requiresTenant && <Button onClick={() => setView({ kind: "edit" })}><Plus size={16} aria-hidden />Add credentials</Button>}
        </div>
        {logins.length === 0 ? <p className="mt-6 border-y border-[var(--admin-row-line)] py-6 text-sm">
          {requiresTenant ? "Save this tenant’s own Telnyx API key in General before adding SIP credentials." : "No SIP logins yet. Numbers without a login use Call Control."}
        </p> : <ul className="mt-5 divide-y divide-[var(--admin-row-line)] border-y border-[var(--admin-row-line)]">
          {logins.map(login => <li key={login.id} className="flex items-center gap-1 py-2 sm:gap-2">
            <p className="min-w-0 flex-1 text-sm wrap-anywhere">
              <span>{loginLabel(login)}</span>{" "}
              <span className="connection-muted whitespace-nowrap">
                ({login.flows === 0 ? "unused" : login.flows === 1 ? "1 flow" : `${login.flows} flows`})
              </span>
            </p>
            {canEdit && login.username && <Button variant="ghost" className="shrink-0 px-2" aria-label={`Edit ${login.username}`}
              onClick={() => setView({ kind: "edit", login })}><Pencil size={16} aria-hidden /><span className="hidden sm:inline">Edit</span></Button>}
            {canEdit && <Button variant="ghost" className="shrink-0 px-2" aria-label={`Remove ${loginLabel(login)}`}
              disabled={login.flows > 0} title={login.flows ? "Remove this login from its flows first" : "Remove credentials"}
              onClick={() => setView({ kind: "remove", login })}><Trash2 size={16} aria-hidden /></Button>}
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

function LoginForm({ login, logins, onCancel, onSave, pending, preview, failure }: {
  login?: SipLogin; logins: SipLogin[]; onCancel: () => void; onSave: (item: Exclude<SipChange, { remove: true }>) => void;
  pending?: boolean; preview?: boolean; failure?: string;
}) {
  const [error, setError] = useState("");
  const hint = useId();
  function submit(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    const data = new FormData(event.currentTarget);
    const username = String(data.get("username")).trim();
    const password = String(data.get("password"));
    const length = new TextEncoder().encode(password).length;
    if (!/^[a-zA-Z0-9]{4,32}$/.test(username)) return setError("Use 4 to 32 letters or digits for the SIP username.");
    if (login && !length) return onCancel();
    if (length < 8 || length > 128)
      return setError("Enter a SIP password of 8 to 128 bytes.");
    if (logins.some(item => item.id !== login?.id && item.username === username))
      return setError("This SIP username is already saved.");
    onSave({ id: login?.id, username, password });
  }
  return <form className="connection-form" onSubmit={submit} onChange={() => setError("")} noValidate>
    <div className="connection-body">
      <div>
        <h3 className="text-sm font-semibold">{login ? "Edit SIP credentials" : "Add SIP credentials"}</h3>
        <p className="connection-hint mt-2">Use the username and password from a Telnyx credential connection.</p>
      </div>
      <div className="connection-fields">
        <label className="connection-field">SIP username
          <input className={credentialInputClass} name="username" readOnly={Boolean(login)} disabled={pending} defaultValue={login?.username ?? ""} placeholder="Enter SIP username" autoComplete="off" autoCapitalize="none" spellCheck={false} maxLength={32} />
        </label>
        <label className="connection-field">SIP password
          <input className={credentialInputClass} name="password" disabled={pending} type="password" placeholder={login ? "Keep saved password" : "Enter SIP password"}
            aria-describedby={hint} autoComplete="new-password" maxLength={128} />
        </label>
        <p id={hint} className="connection-hint">{preview ? "Preview only. Use sample values. Passwords are discarded." : "Vxpipe verifies this login with Telnyx and stores the password encrypted."}</p>
      </div>
      {(error || failure) && <p role="alert" className="connection-error text-sm">{error || failure}</p>}
    </div>
    <footer className="connection-footer">
      <Button type="button" disabled={pending} variant="ghost" onClick={onCancel}>Cancel</Button>
      <Button type="submit" disabled={pending} variant="primary">{pending ? "Saving…" : "Save credentials"}</Button>
    </footer>
  </form>;
}
