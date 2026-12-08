import { useEffect, useState, type FormEvent } from "react";
import { Button } from "../Button";
import { PageToast } from "../PageToast";
import { SetupDialog } from "../SetupDialog";
import { DiagnosticsSettingsControl } from "./DiagnosticsSettingsControl";
import { FormField, FormMessage } from "./FormField";
import { normalizeInstanceUrl } from "./instanceUrl";
import type { DiagnosticsSettings, InstallationSettings } from "./authenticationApi";
import type { PageState, SystemKind } from "./types";

export type InstallationSaveInput = {
  publicUrl: string | null;
  enabled: boolean;
  morseProviderEnabled: boolean;
};

export type InstallationSaveOutcome = {
  installation?: InstallationSettings;
  diagnostics?: DiagnosticsSettings;
  urlError?: string;
  diagnosticsError?: string;
  needsDiagnosticsReload?: boolean;
};

/** Shared presentation for persisted settings and interactive Storybook fixtures. */
export function InstallationSettingsPage({ roleKind, publicUrl, diagnostics, diagnosticsState = "ready", onSave, state = "ready", onRetry, onReloadDiagnostics }: {
  roleKind: SystemKind; publicUrl: string; installationRevision?: number;
  diagnostics?: DiagnosticsSettings; diagnosticsState?: "loading" | "ready" | "unavailable";
  onSave: (next: InstallationSaveInput) => Promise<InstallationSaveOutcome>;
  state?: PageState; onRetry?: () => void; onReloadDiagnostics?: () => void;
}) {
  const [savedUrl, setSavedUrl] = useState(publicUrl);
  const [draft, setDraft] = useState(publicUrl);
  const [savedDiagnostics, setSavedDiagnostics] = useState<DiagnosticsSettings | undefined>(diagnostics);
  const [enabledDraft, setEnabledDraft] = useState(diagnostics?.enabled ?? false);
  const [morseDraft, setMorseDraft] = useState(diagnostics?.morse_provider_enabled ?? false);
  const [proposedUrl, setProposedUrl] = useState<string>();
  const [pending, setPending] = useState(false);
  const [urlError, setUrlError] = useState<string>();
  const [diagnosticsError, setDiagnosticsError] = useState<string>();
  const [urlNotice, setUrlNotice] = useState<string>();
  const [diagnosticsNotice, setDiagnosticsNotice] = useState<string>();
  const [needsReload, setNeedsReload] = useState(false);

  useEffect(() => { setSavedUrl(publicUrl); setDraft(publicUrl); }, [publicUrl]);
  useEffect(() => {
    setSavedDiagnostics(diagnostics);
    if (diagnostics) {
      setEnabledDraft(diagnostics.enabled);
      setMorseDraft(diagnostics.morse_provider_enabled);
    }
    setNeedsReload(false);
    setDiagnosticsError(undefined);
  }, [diagnostics]);

  if (roleKind !== "superadmin" && roleKind !== "admin") return <main className="access-page">
    <h1>Access unavailable</h1>
    <p className="access-lead">Only Admins and Superadmins can manage installation settings.</p>
  </main>;

  const isSuperadmin = roleKind === "superadmin";
  const urlEditable = isSuperadmin && state === "ready";
  const diagnosticsReady = diagnosticsState === "ready" && !!savedDiagnostics;
  const urlTextDirty = urlEditable && draft !== savedUrl;
  const diagnosticsDirty = diagnosticsReady && (enabledDraft !== savedDiagnostics!.enabled || morseDraft !== savedDiagnostics!.morse_provider_enabled);
  // Each section saves independently: a failed/conflicting diagnostics save
  // (needsReload) or an unavailable diagnostics payload must not block URL
  // saves, and a loading/unavailable installation must not block diagnostics.
  const urlSaveable = !!urlTextDirty;
  const diagnosticsSaveable = !!diagnosticsDirty && !needsReload;
  const saveDisabled = pending || (!urlSaveable && !diagnosticsSaveable);

  // While a diagnostics reload is pending the drafts hold a stale revision:
  // send the last confirmed values with a URL save so the route can skip the
  // diagnostics PATCH instead of retrying stale data.
  const diagnosticsForUrlSave = needsReload && savedDiagnostics
    ? { enabled: savedDiagnostics.enabled, morseProviderEnabled: savedDiagnostics.morse_provider_enabled }
    : { enabled: enabledDraft, morseProviderEnabled: morseDraft };

  async function persist(url: string | null, enabled: boolean, morseProviderEnabled: boolean) {
    const urlChanged = isSuperadmin && url !== null && url !== savedUrl;
    const diagChanged = diagnosticsReady &&
      (enabled !== savedDiagnostics!.enabled || morseProviderEnabled !== savedDiagnostics!.morse_provider_enabled);
    setPending(true); setUrlError(undefined); setDiagnosticsError(undefined);
    setUrlNotice(undefined); setDiagnosticsNotice(undefined);
    try {
      const outcome = await onSave({ publicUrl: url, enabled, morseProviderEnabled });
      if (outcome.installation) {
        setSavedUrl(outcome.installation.public_url ?? "");
        setDraft(outcome.installation.public_url ?? "");
        setUrlNotice("Vxpipe URL updated.");
      } else if (!outcome.urlError && urlChanged && url !== null) {
        // Mocks and no-op saves may succeed without echoing the record.
        setSavedUrl(url);
        setDraft(url);
        setUrlNotice("Vxpipe URL updated.");
      }
      if (outcome.diagnostics) {
        setSavedDiagnostics(outcome.diagnostics);
        setEnabledDraft(outcome.diagnostics.enabled);
        setMorseDraft(outcome.diagnostics.morse_provider_enabled);
        setDiagnosticsNotice("Diagnostics setting saved.");
      } else if (!outcome.diagnosticsError && !outcome.needsDiagnosticsReload && diagChanged && savedDiagnostics) {
        setSavedDiagnostics({ ...savedDiagnostics, enabled, morse_provider_enabled: morseProviderEnabled });
        setDiagnosticsNotice("Diagnostics setting saved.");
      }
      if (outcome.urlError) setUrlError(outcome.urlError);
      if (outcome.diagnosticsError) setDiagnosticsError(outcome.diagnosticsError);
      if (outcome.needsDiagnosticsReload) setNeedsReload(true);
      else if (outcome.diagnostics) setNeedsReload(false);
      // The confirmation dialog tracks the URL change only: close it once the
      // URL itself saved, even if the diagnostics half of a combined save
      // failed and still needs attention on the main form.
      if (!outcome.urlError) setProposedUrl(undefined);
      return outcome;
    } catch {
      setDiagnosticsError("Could not confirm this change. Reload diagnostics settings to check the saved value.");
      setNeedsReload(true);
      return { diagnosticsError: "Could not confirm this change." };
    } finally { setPending(false); }
  }

  function submit(event: FormEvent) {
    event.preventDefault(); setUrlError(undefined); setDiagnosticsError(undefined);
    setUrlNotice(undefined); setDiagnosticsNotice(undefined);
    if (urlTextDirty) {
      const result = normalizeInstanceUrl(draft);
      if ("error" in result) { setUrlError(result.error); return; }
      if (result.url !== savedUrl) {
        if (savedUrl) { setProposedUrl(result.url); return; }
        void persist(result.url, diagnosticsForUrlSave.enabled, diagnosticsForUrlSave.morseProviderEnabled);
        return;
      }
      setDraft(result.url);
    } else if (urlEditable) {
      // URL matches the saved value: keep the draft normalized without
      // treating normalization alone (or a blank untouched field) as an
      // error or a save. Blank/invalid text only validates when dirty.
      const result = normalizeInstanceUrl(draft);
      if (!("error" in result) && result.url !== draft) setDraft(result.url);
    }
    if (diagnosticsSaveable) {
      void persist(isSuperadmin ? savedUrl : null, enabledDraft, morseDraft);
    }
  }

  const dismissDiagnosticsNotice = () => setDiagnosticsNotice(undefined);

  return <main className="access-page access-narrow installation-settings">
    <h1>Installation</h1>
    {isSuperadmin ? <>
    <p className="access-lead">Manage the address used by this VxPipe installation. This URL is used by users to access this app and by integrations within the app, such as Telephony and MCPs.</p>
    {state === "loading" ? <p role="status" className="access-message">Loading installation settings…</p> : state === "unavailable" ? <>
      <FormMessage error>Installation settings could not be loaded.</FormMessage>
      <Button onClick={onRetry}>Try again</Button>
    </> : null}
    </> : null}
    <form className="access-form" onSubmit={submit} noValidate>
      {isSuperadmin && state === "ready" ? <>
        <FormField label="Vxpipe URL" type="url" autoComplete="url" spellCheck={false}
          value={draft} disabled={pending}
          hint="Include https:// and a port if needed. HTTP is allowed for localhost."
          onChange={event => { setDraft(event.target.value); setUrlError(undefined); setUrlNotice(undefined); }} />
        {!proposedUrl && urlError ? <FormMessage error>{urlError}</FormMessage> : null}
        {urlNotice ? <p role="status">{urlNotice}</p> : null}
      </> : null}
      <section className="installation-diagnostics" aria-labelledby="installation-diagnostics-heading">
        <h2 id="installation-diagnostics-heading">Diagnostics</h2>
        {diagnosticsState === "loading" ? <p role="status">Loading diagnostics settings…</p>
          : !diagnosticsReady ? <>
            <FormMessage error>Diagnostics settings could not be loaded. Try again.</FormMessage>
            <Button type="button" onClick={onReloadDiagnostics}>Reload diagnostics settings</Button>
          </>
          : <>
            <DiagnosticsSettingsControl enabled={enabledDraft} morseProviderEnabled={morseDraft}
              disabled={pending || needsReload}
              onChange={next => {
                setEnabledDraft(next.enabled); setMorseDraft(next.morseProviderEnabled);
                setDiagnosticsError(undefined); setDiagnosticsNotice(undefined);
              }} />
            {pending ? <p role="status">Saving…</p> : null}
            {diagnosticsNotice ? <PageToast message={diagnosticsNotice} onDismiss={dismissDiagnosticsNotice} /> : null}
            {diagnosticsError ? <FormMessage error>{diagnosticsError}</FormMessage> : null}
            {needsReload ? <Button type="button" onClick={onReloadDiagnostics}>Reload diagnostics settings</Button> : null}
          </>}
      </section>
      <div className="access-actions"><Button className="access-primary" type="submit" disabled={saveDisabled}>{pending ? "Saving…" : "Save changes"}</Button></div>
    </form>
    {proposedUrl ? <SetupDialog title="Change Vxpipe URL?" busy={pending} onClose={() => { setProposedUrl(undefined); setUrlError(undefined); }}>
      <div className="installation-url-confirm">
        <dl>
          <div><dt>Current URL</dt><dd>{savedUrl}</dd></div>
          <div><dt>New URL</dt><dd>{proposedUrl}</dd></div>
        </dl>
        <p className="access-muted">Update phone-provider webhooks that use this installation’s address. MCP clients may need to reconnect with OAuth. Keep the old address reachable until existing calls end.</p>
        {urlError ? <FormMessage error>{urlError}</FormMessage> : null}
        <div className="access-actions">
          <Button type="button" disabled={pending} onClick={() => { setProposedUrl(undefined); setUrlError(undefined); }}>Cancel</Button>
          <Button type="button" className="access-primary" disabled={pending} onClick={() => void persist(proposedUrl, diagnosticsForUrlSave.enabled, diagnosticsForUrlSave.morseProviderEnabled)}>{pending ? "Saving…" : "Change URL"}</Button>
        </div>
      </div>
    </SetupDialog> : null}
  </main>;
}
