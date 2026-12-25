import { useContext, useEffect, useMemo, useState } from "react";
import { VoiceFieldView } from "./voice-field-view";
import type { Voice, VoiceCatalogClient, VoiceScope } from "../voiceCatalog";
import type { SourceIssue } from "./types";
import { VoicePicker } from "./voice-picker";
import { OpenedParticipantKeys, useVoiceSummary } from "./voice-summary-context";
import { fieldKeyForVoicePath, normalizeCredentialName, openedVoiceSelection, summaryMatchesSelection } from "./voice-summaries";

type Props = VoiceScope & { languages?: string[]; filterLanguages?: string[]; client: VoiceCatalogClient; value: string; defaultVoice?: string; onChange: (id: string) => void; path: string[]; issues?: SourceIssue[]; disabled?: boolean };

const voiceCaches = new WeakMap<object, Map<string, Voice>>();
function readCachedVoice(owner: object, identity: string): Voice | undefined {
  return voiceCaches.get(owner)?.get(identity);
}
function writeCachedVoice(owner: object, identity: string, voice: Voice): void {
  let cache = voiceCaches.get(owner);
  if (!cache) {
    cache = new Map();
    voiceCaches.set(owner, cache);
  }
  cache.set(identity, voice);
}

export function VoiceField({ languages = [], filterLanguages, client, provider, model, capability, credential_name = "default", value, defaultVoice, onChange, path, issues, disabled }: Props) {
  const scope = useMemo(() => ({ provider, model, capability, credential_name }), [provider, model, capability, credential_name]);
  const openedKeys = useContext(OpenedParticipantKeys);
  const fieldKey = fieldKeyForVoicePath(path, capability, openedKeys);
  const { state: summaryState, summary, retry: batchRetry, opened } = useVoiceSummary(fieldKey);
  const cacheOwner = opened ?? client;
  const original = opened?.flowDefinition && openedVoiceSelection(opened.flowDefinition, path, capability, openedKeys);
  const parameter = path.at(-1);
  const originalVoice = parameter && original?.options?.[parameter];
  const originalScope = original?.provider === provider && original.model === model &&
    normalizeCredentialName(original.credential_name) === credential_name;
  const originalId = typeof originalVoice === "string" && originalVoice ? originalVoice : defaultVoice;
  const identity = JSON.stringify([fieldKey ?? path, scope, value]);
  const edited = !!opened?.flowDefinition && (!originalScope || originalId !== value);
  const summaryUsable = !edited && !!summary && !!value && summaryMatchesSelection(summary, { provider, credential_name, voiceId: value });
  const [resolved, setResolved] = useState<{ client: VoiceCatalogClient; owner: object; identity: string; voice: Voice | null; failed?: boolean }>();
  const result = resolved?.client === client && resolved.owner === cacheOwner && resolved.identity === identity ? resolved : undefined;
  const cached = !result && !!value ? readCachedVoice(cacheOwner, identity) : undefined;
  const effective = result ?? (cached ? { voice: cached, failed: false } : undefined);
  const waitingForBatch = !edited && (summaryState === "idle" || summaryState === "loading");
  const batchFailed = !edited && summaryState === "error" && !!value && !effective && !summaryUsable;
  const shouldFetch = !!value && !effective && (edited || !summaryState);
  useEffect(() => {
    if (!shouldFetch) return;
    const controller = new AbortController();
    client.get(scope, value, controller.signal).then(voice => {
      if (controller.signal.aborted) return;
      if (voice) writeCachedVoice(cacheOwner, identity, voice);
      setResolved({ client, owner: cacheOwner, identity, voice });
    }).catch(() => { if (!controller.signal.aborted) setResolved({ client, owner: cacheOwner, identity, voice: null, failed: true }); });
    return () => controller.abort();
  }, [client, cacheOwner, scope, value, identity, shouldFetch]);
  const voice = effective?.voice ?? (summaryUsable ? summary : undefined) ?? null;
  const preferred = provider === "mistral" ? languages.map(code => code.split("-")[0]!.toLowerCase()) : [];
  const locales = voice?.attributes.find(attribute => attribute.key === "language")?.value;
  const mismatch = preferred.length > 0 && locales && !locales.split(", ").some(locale => preferred.includes(locale.split("-")[0]!.toLowerCase()));
  const loading = !!value && !effective && !summaryUsable && (waitingForBatch || shouldFetch);
  const failed = effective?.failed ?? false;
  const name = loading ? "Loading voice details…" : voice?.name || (value ? "Voice name unavailable" : "Choose a voice");
  // Voice type is a catalog grouping, not a property of how the voice sounds.
  const details = voice?.attributes.filter(attribute => attribute.key !== "type").slice(0, 3).map(attribute => attribute.value).join(" · ");
  return <VoiceFieldView
    path={path} issues={issues} disabled={disabled} name={name} details={details}
    hasValue={!!value} loading={loading} unavailable={voice === null && !!value}
    mismatchedLanguages={mismatch ? locales : undefined}
    failure={batchFailed ? { kind: "summary", retry: () => batchRetry?.() }
      : failed ? { kind: "details", retry: () => setResolved(undefined) } : undefined}
    renderPicker={({ onReturnFocus, onClose }) => <VoicePicker initialLanguage={preferred.find(code => !filterLanguages || filterLanguages.includes(code))} key={identity} client={client} scope={scope} current={voice ?? (value ? { id: value, name, attributes: [] } : undefined)}
      onReturnFocus={onReturnFocus} onClose={onClose} onSelect={(voiceId, details) => {
        if (details) {
          const nextIdentity = JSON.stringify([fieldKey ?? path, scope, voiceId]);
          writeCachedVoice(cacheOwner, nextIdentity, details);
          setResolved({ client, owner: cacheOwner, identity: nextIdentity, voice: details });
        }
        onChange(voiceId);
        onClose();
      }} />}
  />;
}
