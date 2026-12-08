import type { DiagnosticsSettings } from "./authenticationApi";

export type DiagnosticsSettingsApi = {
  diagnosticsSettings(): Promise<DiagnosticsSettings>;
  updateDiagnosticsSettings(enabled: boolean, morseProviderEnabled: boolean, revision: number): Promise<DiagnosticsSettings>;
};

/** Normalizes stored diagnostics payloads; missing opt-ins default to off. */
export function normalizeDiagnosticsSettings(value: unknown): DiagnosticsSettings {
  if (typeof value !== "object" || value === null) {
    throw new Error("Diagnostics settings could not be read.");
  }
  const record = value as Record<string, unknown>;
  if (typeof record.enabled !== "boolean" || !Number.isSafeInteger(record.revision) || (record.revision as number) < 0) {
    throw new Error("Diagnostics settings could not be read.");
  }
  const morse = record.morse_provider_enabled;
  if (morse !== undefined && typeof morse !== "boolean") {
    throw new Error("Diagnostics settings could not be read.");
  }
  return {
    enabled: record.enabled,
    morse_provider_enabled: morse ?? false,
    revision: record.revision as number,
  };
}

/**
 * Deferred diagnostics checkboxes. Edits only update the draft; the parent
 * Installation page persists both checkboxes with its shared Save button.
 */
export function DiagnosticsSettingsControl({ enabled, morseProviderEnabled, disabled, onChange }: {
  enabled: boolean; morseProviderEnabled: boolean; disabled?: boolean;
  onChange: (next: { enabled: boolean; morseProviderEnabled: boolean }) => void;
}) {
  return <div className="installation-diagnostics-controls">
    <label className="installation-benchmark-control">
      <input type="checkbox" checked={enabled} disabled={disabled}
        onChange={event => onChange({ enabled: event.target.checked, morseProviderEnabled })} />
      <span>Benchmark using Silero VAD</span>
    </label>
    <label className="installation-morse-control">
      <input type="checkbox" checked={morseProviderEnabled} disabled={disabled}
        onChange={event => onChange({ enabled, morseProviderEnabled: event.target.checked })} />
      <span>Enable MorseCode provider</span>
    </label>
  </div>;
}
