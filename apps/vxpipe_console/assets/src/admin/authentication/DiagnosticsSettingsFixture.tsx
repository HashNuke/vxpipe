import { saveStoryMorseProvider, storyMorseProviderEnabled } from "../stories/morseProviderFixture";
import { useRef, useState } from "react";
import { InstallationSettingsPage, type InstallationSaveOutcome } from "./InstallationSettingsPage";
import type { DiagnosticsSettings } from "./authenticationApi";
import type { PageState, SystemKind } from "./types";

/** Story-only state: does not contact the API or enable runtime capture. */
export type DiagnosticsScenario = "conflict";
export function DiagnosticsSettingsFixture({ behavior, state, scenario, roleKind = "superadmin", initialPublicUrl = "https://calls.example.test" }: {
  behavior?: string; state?: string; scenario?: DiagnosticsScenario;
  roleKind?: SystemKind; initialPublicUrl?: string;
}) {
  const [installation, setInstallation] = useState({ public_url: initialPublicUrl, revision: 0 });
  const [initialDiagnostics] = useState(() => ({ enabled: false, morse_provider_enabled: storyMorseProviderEnabled(), revision: 0 }));
  const savedDiagnostics = useRef<DiagnosticsSettings>(initialDiagnostics);
  const conflictPending = useRef(scenario === "conflict");
  const [installationState, setInstallationState] = useState<PageState>(
    state === "loading" || state === "unavailable" ? state : "ready",
  );
  const [diagnosticsState, setDiagnosticsState] = useState<"loading" | "ready" | "unavailable">(
    state === "loading" || state === "unavailable" ? state : "ready",
  );
  const [diagnostics, setDiagnostics] = useState<DiagnosticsSettings | undefined>(
    state === "ready" || state === undefined ? initialDiagnostics : undefined,
  );

  async function onSave({ publicUrl, enabled, morseProviderEnabled }: {
    publicUrl: string | null; enabled: boolean; morseProviderEnabled: boolean;
  }): Promise<InstallationSaveOutcome> {
    if (behavior === "pending") return new Promise<InstallationSaveOutcome>(() => {});
    const outcome: InstallationSaveOutcome = {};
    const urlChanged = publicUrl !== null && publicUrl !== installation.public_url;
    const diagChanged = enabled !== savedDiagnostics.current.enabled ||
      morseProviderEnabled !== savedDiagnostics.current.morse_provider_enabled;
    if (behavior === "failure") {
      if (urlChanged) outcome.urlError = "Changes could not be saved. Try again. Your previous settings are unchanged.";
      if (diagChanged) {
        outcome.diagnosticsError = "Could not confirm this change. Reload diagnostics settings to check the saved value.";
        outcome.needsDiagnosticsReload = true;
      }
      return outcome;
    }
    if (urlChanged && publicUrl !== null) {
      const next = { public_url: publicUrl, revision: installation.revision + 1 };
      setInstallation(next);
      outcome.installation = next;
    }
    if (conflictPending.current && diagChanged) {
      conflictPending.current = false;
      savedDiagnostics.current = { enabled: true, morse_provider_enabled: savedDiagnostics.current.morse_provider_enabled, revision: savedDiagnostics.current.revision + 1 };
      outcome.diagnosticsError = "This setting changed elsewhere. Reload before saving again.";
      outcome.needsDiagnosticsReload = true;
      return outcome;
    }
    if (diagChanged) {
      savedDiagnostics.current = { enabled, morse_provider_enabled: morseProviderEnabled, revision: savedDiagnostics.current.revision + 1 };
      saveStoryMorseProvider(morseProviderEnabled);
      outcome.diagnostics = savedDiagnostics.current;
    }
    return outcome;
  }

  return <InstallationSettingsPage
    roleKind={roleKind}
    publicUrl={installation.public_url}
    installationRevision={installation.revision}
    diagnostics={diagnostics}
    diagnosticsState={diagnosticsState}
    state={installationState}
    onRetry={() => setInstallationState("ready")}
    onReloadDiagnostics={() => {
      setDiagnostics({ ...savedDiagnostics.current });
      setDiagnosticsState("ready");
    }}
    onSave={onSave}
  />;
}
