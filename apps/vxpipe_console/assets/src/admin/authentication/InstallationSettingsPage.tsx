import { useEffect, useState, type FormEvent } from "react";
import { InstallationAccessUnavailable, InstallationSettingsView } from "./InstallationSettingsView";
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

/** Owns drafts, validation and independent save outcomes for both settings sections. */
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

  if (roleKind !== "superadmin" && roleKind !== "admin") return <InstallationAccessUnavailable />;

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

  function closeConfirmation() {
    setProposedUrl(undefined);
    setUrlError(undefined);
  }

  return <InstallationSettingsView
    state={state}
    url={isSuperadmin ? {
      draft, savedUrl, proposedUrl, urlError, urlNotice, onRetry,
      onChange: value => { setDraft(value); setUrlError(undefined); setUrlNotice(undefined); },
      onClose: closeConfirmation,
      onConfirm: () => {
        if (proposedUrl) void persist(proposedUrl, diagnosticsForUrlSave.enabled, diagnosticsForUrlSave.morseProviderEnabled);
      },
    } : undefined}
    diagnosticsState={diagnosticsState === "loading" ? "loading" : diagnosticsReady ? "ready" : "unavailable"}
    enabledDraft={enabledDraft}
    morseDraft={morseDraft}
    diagnosticsError={diagnosticsError}
    diagnosticsNotice={diagnosticsNotice}
    needsReload={needsReload}
    pending={pending}
    saveDisabled={saveDisabled}
    onDiagnostics={next => {
      setEnabledDraft(next.enabled);
      setMorseDraft(next.morseProviderEnabled);
      setDiagnosticsError(undefined);
      setDiagnosticsNotice(undefined);
    }}
    dismissDiagnosticsNotice={() => setDiagnosticsNotice(undefined)}
    onReloadDiagnostics={onReloadDiagnostics}
    onSubmit={submit}
  />;
}
