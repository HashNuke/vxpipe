import type { EditorFetch } from "./editor-api";
import type { FlowSource } from "./types";
import { isTransferDestination } from "./transfer-destination";
import { record } from "./validationFields";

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
export type OpenedVoiceSummaries = { flowId: string; revision: number; summaries?: VoiceSummaries; source?: FlowSource };

export function participantVoiceFieldKey(participantId: string, capability: VoiceCapability): string {
  return JSON.stringify([participantId, capability]);
}

export function defaultsVoiceFieldKey(capability: VoiceCapability): string {
  return JSON.stringify([capability]);
}

export function openingAudioFieldKey(): string {
  return JSON.stringify(["opening_audio"]);
}

function originalParticipantKey(current: string, openedKeys?: ReadonlyMap<string, string>): string | undefined {
  if (!openedKeys) return current;
  for (const [original, key] of openedKeys) {
    if (key === current) return original;
  }
}

/** Derives the summaries field key from a voice field path. Participant paths look
 * like `["participants", id, "capabilities", kind, ...]`; defaults paths like
 * `["defaults", "capabilities", kind, ...]`. Returns undefined for other paths. */
export function fieldKeyForVoicePath(path: string[], capability: VoiceCapability, openedKeys?: ReadonlyMap<string, string>): string | undefined {
  if (path[0] === "participants" && typeof path[1] === "string" && path[1]) {
    const original = originalParticipantKey(path[1], openedKeys);
    return original === undefined ? undefined : participantVoiceFieldKey(original, capability);
  }
  if (path[0] === "defaults") return defaultsVoiceFieldKey(capability);
  if (path[0] === "opening_audio") return openingAudioFieldKey();
  return undefined;
}

export function openedVoiceSelection(source: FlowSource, path: string[], capability: VoiceCapability, openedKeys?: ReadonlyMap<string, string>) {
  const fallback = source.defaults?.capabilities?.[capability];
  if (path[0] === "defaults") return fallback;
  if (path[0] === "opening_audio" && source.opening_audio?.type === "text") {
    return source.opening_audio.text_to_speech ?? fallback;
  }
  if (path[0] === "participants" && path[1]) {
    const original = originalParticipantKey(path[1], openedKeys);
    const participant = original === undefined || !Object.hasOwn(source.participants, original)
      ? undefined : source.participants[original];
    if (participant?.type === "human") {
      // Briefing voice only: transfer-admitted humans inherit or override the
      // call TTS. Other humans get no briefing voice and human STS stays rejected.
      if (capability !== "text_to_speech") return undefined;
      if (original === undefined || !isTransferDestination(source, original)) return undefined;
      return participant.capabilities?.[capability] ?? fallback;
    }
    if (participant?.type === "agent") {
      // Effective-path only: a dormant override stays stored and editable, but it
      // has no effective voice summary until the agent switches to its path.
      const effective = participant.model_type ?? source.defaults?.model_type ?? "llm";
      if (effective === "llm" && capability === "speech_to_speech") return undefined;
      if (effective === "speech_to_speech" && capability === "text_to_speech") return undefined;
      return participant.capabilities?.[capability] ?? fallback;
    }
  }
}

const text = (value: unknown, limit: number): value is string => typeof value === "string" && value.length > 0 && value.length <= limit;

function voiceSummary(value: unknown): value is VoiceSummary {
  if (!record(value) || !text(value.id, 128) || !text(value.name, 256)) return false;
  if (!text(value.provider, 128) || !text(value.credential_name, 128)) return false;
  if (!Array.isArray(value.attributes) || value.attributes.length > 20) return false;
  return value.attributes.every((attribute) =>
    record(attribute) && text(attribute.key, 128) && text(attribute.label, 128) && typeof attribute.value === "string" && attribute.value.length <= 128);
}

/** Normalize the nested HTTP projection to the editor's existing field keys. */
export function parseInlineVoiceSummaries(value: unknown): VoiceSummaries | undefined {
  if (!record(value) || !record(value.participants)) return undefined;
  const summaries: VoiceSummaries = Object.create(null);
  const addSummary = (key: string, summary: unknown) => {
    if (summary !== null && !voiceSummary(summary)) return false;
    summaries[key] = summary;
    return true;
  };
  const addCapabilities = (capabilities: unknown, keyForCapability: (capability: VoiceCapability) => string) => {
    if (!record(capabilities)) return false;
    for (const [capability, summary] of Object.entries(capabilities)) {
      if (capability !== "text_to_speech" && capability !== "speech_to_speech") return false;
      if (!addSummary(keyForCapability(capability), summary)) return false;
    }
    return true;
  };
  if (!addCapabilities(value.defaults, defaultsVoiceFieldKey)) return undefined;
  for (const [participant, capabilities] of Object.entries(value.participants)) {
    if (!addCapabilities(capabilities, (capability) => participantVoiceFieldKey(participant, capability))) return undefined;
  }
  if (Object.hasOwn(value, "opening_audio") && !addSummary(openingAudioFieldKey(), value.opening_audio)) return undefined;
  return summaries;
}

/** The revision-scoped fallback retains the existing flat wire format. */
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
    async fetchSummaries(flowId: string, revision: number, signal: AbortSignal): Promise<VoiceSummaries> {
      const params = new URLSearchParams({ revision: String(revision) });
      const path = `/api/tenants/${encodeURIComponent(tenant)}/flows/${encodeURIComponent(flowId)}/voice-summaries?${params}`;
      const response = await fetch(path, { signal, credentials: "same-origin", cache: "no-store", headers: { accept: "application/json" } });
      if (!response.ok) throw new Error("Voice summaries are unavailable");
      const body: unknown = await response.json();
      return parseVoiceSummaries(body);
    },
  };
}
export type VoiceSummariesClient = ReturnType<typeof createVoiceSummariesClient>;
