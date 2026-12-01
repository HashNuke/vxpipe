import type { EditorFetch } from "./editor-api";
import { record } from "./validationFields";

/** One selected-voice summary for a single voice field of one call spec revision.
 *
 * Backend contract: `GET /api/tenants/:tenant/call-specs/:id/voice-summaries?revision=N`
 * returns `{ summaries: { [fieldKey]: voice | null } }` where each voice is
 * `{ provider, credential_name, id, name, attributes }`. Field keys are
 * `JSON.stringify([participantId, capability])` for participant voices,
 * `JSON.stringify([capability])` for default capability voices and
 * `JSON.stringify(["opening_audio"])` for the call-level opening-audio voice.
 * Missing and null entries mean unresolved and never affect other fields.
 * A summary matches only on full provider, credential and voice identity.
 */
export type VoiceCapability = "text_to_speech" | "speech_to_speech";
export type VoiceSummaryAttribute = { key: string; label: string; value: string };
export type VoiceSummary = {
  id: string;
  name: string;
  attributes: VoiceSummaryAttribute[];
  provider: string;
  credential_name: string;
};
export type VoiceSummaries = Record<string, VoiceSummary | null>;

export function participantVoiceFieldKey(participantId: string, capability: VoiceCapability): string {
  return JSON.stringify([participantId, capability]);
}

export function defaultsVoiceFieldKey(capability: VoiceCapability): string {
  return JSON.stringify([capability]);
}

export function openingAudioFieldKey(): string {
  return JSON.stringify(["opening_audio"]);
}

/** Derives the summaries field key from a voice field path. Participant paths look
 * like `["participants", id, "capabilities", kind, ...]`; defaults paths like
 * `["defaults", "capabilities", kind, ...]`. Returns undefined for other paths. */
export function fieldKeyForVoicePath(path: string[], capability: VoiceCapability, openedKeys?: ReadonlyMap<string, string>): string | undefined {
  if (path[0] === "participants" && typeof path[1] === "string" && path[1]) {
    if (!openedKeys) return participantVoiceFieldKey(path[1], capability);
    for (const [original, current] of openedKeys) {
      if (current === path[1]) return participantVoiceFieldKey(original, capability);
    }
    return undefined;
  }
  if (path[0] === "defaults") return defaultsVoiceFieldKey(capability);
  if (path[0] === "opening_audio") return openingAudioFieldKey();
  return undefined;
}

const text = (value: unknown, limit: number): value is string => typeof value === "string" && value.length > 0 && value.length <= limit;

function voiceSummary(value: unknown): value is VoiceSummary {
  if (!record(value) || !text(value.id, 128) || !text(value.name, 256)) return false;
  if (!text(value.provider, 128) || !text(value.credential_name, 128)) return false;
  if (!Array.isArray(value.attributes) || value.attributes.length > 20) return false;
  return value.attributes.every((attribute) =>
    record(attribute) && text(attribute.key, 128) && text(attribute.label, 128) && typeof attribute.value === "string" && attribute.value.length <= 128);
}

export function parseVoiceSummaries(body: unknown): VoiceSummaries {
  if (!record(body) || !record(body.summaries)) throw new Error("Invalid voice summaries response");
  const summaries: VoiceSummaries = Object.create(null);
  for (const [key, value] of Object.entries(body.summaries)) {
    if (value === null) {
      Object.defineProperty(summaries, key, { value: null, writable: true, enumerable: true, configurable: true });
      continue;
    }
    if (!voiceSummary(value)) throw new Error("Invalid voice summaries response");
    Object.defineProperty(summaries, key, { value: {
      id: value.id,
      name: value.name,
      attributes: value.attributes.map((attribute) => ({ key: attribute.key, label: attribute.label, value: attribute.value })),
      provider: value.provider,
      credential_name: value.credential_name,
    }, writable: true, enumerable: true, configurable: true });
  }
  return summaries;
}

/** Missing credential names read as the default binding, matching the voice catalog. */
export function normalizeCredentialName(name?: string): string {
  return name ?? "default";
}

export type VoiceSelectionIdentity = { provider: string; credential_name?: string; voiceId: string };

/** A summary describes the field only when its full provider, credential and
 * voice identity matches the field's current (effective, defaults-resolved)
 * selection. Model is not part of the key. */
export function summaryMatchesSelection(summary: VoiceSummary | null | undefined, selection: VoiceSelectionIdentity): boolean {
  if (!summary) return false;
  if (summary.id !== selection.voiceId) return false;
  if (summary.provider !== selection.provider) return false;
  return summary.credential_name === normalizeCredentialName(selection.credential_name);
}

export function createVoiceSummariesClient(tenant: string, fetch: EditorFetch) {
  return {
    async fetchSummaries(callSpecId: string, revision: number, signal: AbortSignal): Promise<VoiceSummaries> {
      const params = new URLSearchParams({ revision: String(revision) });
      const path = `/api/tenants/${encodeURIComponent(tenant)}/call-specs/${encodeURIComponent(callSpecId)}/voice-summaries?${params}`;
      const response = await fetch(path, { signal, credentials: "same-origin", cache: "no-store", headers: { accept: "application/json" } });
      if (!response.ok) throw new Error("Voice summaries are unavailable");
      const body: unknown = await response.json();
      return parseVoiceSummaries(body);
    },
  };
}
export type VoiceSummariesClient = ReturnType<typeof createVoiceSummariesClient>;
