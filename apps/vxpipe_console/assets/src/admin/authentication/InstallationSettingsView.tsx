import type { FormEvent } from "react";
import { Button } from "../Button";
import { PageToast } from "../PageToast";
import { SetupDialog } from "../SetupDialog";
import { DiagnosticsSettingsControl } from "./DiagnosticsSettingsControl";
import { FormField, FormMessage } from "./FormField";
import type { PageState } from "./types";

export function InstallationAccessUnavailable() {
  return <main className="access-page">
    <h1>Access unavailable</h1>
    <p className="access-lead">Only Admins and Superadmins can manage installation settings.</p>
  </main>;
}

type InstallationUrl = {
  draft: string;
  savedUrl: string;
  proposedUrl?: string;
  urlError?: string;
  urlNotice?: string;
  onRetry?: () => void;
  onChange: (value: string) => void;
  onConfirm: () => void;
  onClose: () => void;
};

export function InstallationSettingsView({
  state, url, diagnosticsState, enabledDraft, morseDraft, diagnosticsNotice, diagnosticsError,
  pending, needsReload, saveDisabled, onDiagnostics, onReloadDiagnostics, dismissDiagnosticsNotice, onSubmit,
}: {
  state: PageState;
  url?: InstallationUrl;
  diagnosticsState: PageState;
  enabledDraft: boolean;
  morseDraft: boolean;
  diagnosticsNotice?: string;
  diagnosticsError?: string;
  pending: boolean;
  needsReload: boolean;
  saveDisabled: boolean;
  onDiagnostics: (next: { enabled: boolean; morseProviderEnabled: boolean }) => void;
  onReloadDiagnostics?: () => void;
  dismissDiagnosticsNotice: () => void;
  onSubmit: (event: FormEvent) => void;
}) {
  return <main className="access-page access-narrow installation-settings">
    <h1>Installation</h1>
    {url ? <>
    <p className="access-lead">Manage the address used by this VxPipe installation. This URL is used by users to access this app and by integrations within the app, such as Telephony and MCPs.</p>
    {state === "loading" ? <p role="status" className="access-message">Loading installation settings…</p> : state === "unavailable" ? <>
      <FormMessage error>Installation settings could not be loaded.</FormMessage>
      <Button onClick={url.onRetry}>Try again</Button>
    </> : null}
    </> : null}
    <form className="access-form" onSubmit={onSubmit} noValidate>
      {url && state === "ready" ? <>
        <FormField label="Vxpipe URL" type="url" autoComplete="url" spellCheck={false}
          value={url.draft} disabled={pending}
          hint="Include https:// and a port if needed. HTTP is allowed for localhost."
          onChange={event => url.onChange(event.target.value)} />
        {!url.proposedUrl && url.urlError ? <FormMessage error>{url.urlError}</FormMessage> : null}
        {url.urlNotice ? <p role="status">{url.urlNotice}</p> : null}
      </> : null}
      <section className="installation-diagnostics" aria-labelledby="installation-diagnostics-heading">
        <h2 id="installation-diagnostics-heading">Diagnostics</h2>
        {diagnosticsState === "loading" ? <p role="status">Loading diagnostics settings…</p>
          : diagnosticsState === "unavailable" ? <>
            <FormMessage error>Diagnostics settings could not be loaded. Try again.</FormMessage>
            <Button type="button" onClick={onReloadDiagnostics}>Reload diagnostics settings</Button>
          </>
          : <>
            <DiagnosticsSettingsControl enabled={enabledDraft} morseProviderEnabled={morseDraft}
              disabled={pending || needsReload}
              onChange={onDiagnostics} />
            {pending ? <p role="status">Saving…</p> : null}
            {diagnosticsNotice ? <PageToast message={diagnosticsNotice} onDismiss={dismissDiagnosticsNotice} /> : null}
            {diagnosticsError ? <FormMessage error>{diagnosticsError}</FormMessage> : null}
            {needsReload ? <Button type="button" onClick={onReloadDiagnostics}>Reload diagnostics settings</Button> : null}
          </>}
      </section>
      <div className="access-actions"><Button className="access-primary" type="submit" disabled={saveDisabled}>{pending ? "Saving…" : "Save changes"}</Button></div>
    </form>
    {url?.proposedUrl ? <SetupDialog title="Change Vxpipe URL?" busy={pending} onClose={url.onClose}>
      <div className="installation-url-confirm">
        <dl>
          <div><dt>Current URL</dt><dd>{url.savedUrl}</dd></div>
          <div><dt>New URL</dt><dd>{url.proposedUrl}</dd></div>
        </dl>
        <p className="access-muted">Update phone-provider webhooks that use this installation’s address. MCP clients may need to reconnect with OAuth. Keep the old address reachable until existing calls end.</p>
        {url.urlError ? <FormMessage error>{url.urlError}</FormMessage> : null}
        <div className="access-actions">
          <Button type="button" disabled={pending} onClick={url.onClose}>Cancel</Button>
          <Button type="button" className="access-primary" disabled={pending} onClick={url.onConfirm}>{pending ? "Saving…" : "Change URL"}</Button>
        </div>
      </div>
    </SetupDialog> : null}
  </main>;
}
