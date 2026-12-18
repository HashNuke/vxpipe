import { useEffect, useState } from "react";
import { VoicePickerView } from "./voice-picker-view";
import type { Voice, VoiceCatalogClient, VoiceCatalogDescriptor, VoiceCatalogPage, VoiceCatalogQuery, VoiceScope } from "../voiceCatalog";

type Props = { initialLanguage?: string; client: VoiceCatalogClient; scope: VoiceScope; current?: Voice; onSelect: (id: string, details?: Voice) => void; onClose: () => void; onReturnFocus: () => void };

export function VoicePicker({ initialLanguage, client, scope, current, onSelect, onClose, onReturnFocus }: Props) {
  const [descriptor, setDescriptor] = useState<VoiceCatalogDescriptor>();
  const initialFilters: VoiceCatalogQuery["filters"] = initialLanguage ? {language: initialLanguage} : {};
  const [query, setQuery] = useState<VoiceCatalogQuery>({ search: "", filters: initialFilters, cursor: null });
  const [result, setResult] = useState<{ query: VoiceCatalogQuery; page: VoiceCatalogPage; cursors: string[]; limited: boolean }>();
  const [error, setError] = useState(false);
  const [refreshMessage, setRefreshMessage] = useState("");
  const [refreshing, setRefreshing] = useState(false);
  useEffect(() => {
    const controller = new AbortController();
    Promise.all([client.describe(scope, controller.signal), client.list(scope, query, controller.signal)]).then(([description, page]) => {
      if (controller.signal.aborted) return;
      setDescriptor(description); setError(false);
      setResult(previous => {
        const cursors = query.cursor ? [...(previous?.cursors ?? []), query.cursor] : [];
        // Bound the mounted list to 20 pages, including empty/duplicate pages.
        const limited = !!page.nextCursor && (cursors.length >= 19 || cursors.includes(page.nextCursor));
        const voices = query.cursor && previous ? [...new Map([...previous.page.voices, ...page.voices].map(voice => [voice.id, voice])).values()] : page.voices;
        return { query, cursors, limited, page: { ...page, voices, nextCursor: limited ? null : page.nextCursor } };
      });
    }).catch(() => { if (!controller.signal.aborted) setError(true); });
    return () => controller.abort();
  }, [client, scope, query]);
  const loading = !error && result?.query !== query;
  const library = scope.provider === "soniox"
    ? { href: "https://console.soniox.com/", label: "Listen in Soniox Console" }
    : scope.provider === "assemblyai"
      ? { href: "https://www.assemblyai.com/dashboard/text-to-speech/voices", label: "Listen in AssemblyAI voice library" }
      : undefined;
  async function refreshCatalog() {
    if (!client.refresh) return false;
    setRefreshing(true);
    try {
      const status = await client.refresh(scope);
      setRefreshMessage(status === "fresh" ? "Voices checked recently" : "Voice refresh queued");
      setError(false);
      setQuery(latest => ({ ...latest, cursor: null }));
      return true;
    } catch {
      setRefreshMessage("Couldn’t refresh voices");
      return false;
    } finally {
      setRefreshing(false);
    }
  }

  return <VoicePickerView
    current={current} descriptor={descriptor} query={query} page={result?.page} limited={result?.limited}
    loading={loading} error={error} refreshing={refreshing} refreshMessage={refreshMessage} library={library}
    previewUrl={descriptor?.preview && client.previewUrl ? id => client.previewUrl!(scope, id) : undefined}
    onRefresh={descriptor?.cached && client.refresh ? refreshCatalog : undefined}
    onQuery={next => { setError(false); setQuery(next); }}
    onRetry={() => { setError(false); setResult(undefined); setQuery({ ...query, cursor: null }); }}
    onSelect={onSelect} onClose={onClose} onReturnFocus={onReturnFocus}
  />;
}
