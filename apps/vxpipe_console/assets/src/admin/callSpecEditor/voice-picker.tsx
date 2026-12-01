import { useEffect, useId, useRef, useState } from "react";
import { Pause, Play, Search, SlidersHorizontal } from "lucide-react";
import { Button } from "../components/ui/button";
import { Badge } from "../components/ui/badge";
import { Input } from "../components/ui/input";
import { Dialog, DialogContent, DialogDescription, DialogHeader, DialogTitle } from "../components/ui/dialog";
import { RadioGroup, RadioGroupItem } from "../components/ui/radio-group";
import { Skeleton } from "../components/ui/skeleton";
import type { Voice, VoiceCatalogClient, VoiceCatalogDescriptor, VoiceCatalogPage, VoiceCatalogQuery, VoiceScope } from "../voiceCatalog";
import { VoiceFilterControl } from "./voice-filters";

type Props = { initialLanguage?: string; client: VoiceCatalogClient; scope: VoiceScope; current?: Voice; onSelect: (id: string, details?: Voice) => void; onClose: () => void; onReturnFocus: () => void };
type Preview = { id: string; status: "loading" | "playing" | "paused" | "error" };

export function VoicePicker({ initialLanguage, client, scope, current, onSelect, onClose, onReturnFocus }: Props) {
  const id = useId();
  const [descriptor, setDescriptor] = useState<VoiceCatalogDescriptor>();
  const initialFilters: VoiceCatalogQuery["filters"] = initialLanguage ? {language: initialLanguage} : {};
  const [query, setQuery] = useState<VoiceCatalogQuery>({ search: "", filters: initialFilters, cursor: null });
  const [draft, setDraft] = useState({ search: "", filters: initialFilters } as Pick<VoiceCatalogQuery, "search" | "filters">);
  const [applied, setApplied] = useState(false);
  const [result, setResult] = useState<{ query: VoiceCatalogQuery; page: VoiceCatalogPage; cursors: string[]; limited: boolean }>();
  const [error, setError] = useState(false);
  const [refreshMessage, setRefreshMessage] = useState("");
  const [refreshing, setRefreshing] = useState(false);
  const [retry, setRetry] = useState(0);
  const [preview, setPreview] = useState<Preview>();
  const player = useRef<HTMLAudioElement>(null);
  const playRequest = useRef(0);
  const [draftSelection, setDraftSelection] = useState<Voice>();
  const [showFilters, setShowFilters] = useState(false);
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
  }, [client, scope, query, retry]);
  const loading = !error && result?.query !== query;
  const page = result?.page;
  const selected = draftSelection === undefined ? current : draftSelection;
  const canPreview = !!descriptor?.preview && !!client.previewUrl;
  useEffect(() => {
    const audio = player.current;
    return () => {
      playRequest.current++;
      if (audio?.hasAttribute("src")) audio.pause();
    };
  }, [canPreview]);
  function togglePreview(voice: Voice) {
    const audio = player.current;
    if (!audio || !client.previewUrl) return;
    const request = ++playRequest.current;
    if (preview?.id === voice.id && (preview.status === "loading" || preview.status === "playing")) {
      audio.pause();
      setPreview({ id: voice.id, status: "paused" });
      return;
    }
    if (preview?.id !== voice.id || preview.status === "error") audio.src = client.previewUrl(scope, voice.id);
    setPreview({ id: voice.id, status: "loading" });
    void audio.play().then(
      () => { if (playRequest.current === request) setPreview({ id: voice.id, status: "playing" }); },
      () => { if (playRequest.current === request) setPreview({ id: voice.id, status: "error" }); },
    );
  }
  const changeQuery = (next: VoiceCatalogQuery) => {
    if (!next.cursor && preview) {
      playRequest.current++;
      player.current?.pause();
      setPreview(undefined);
    }
    setError(false);
    setQuery(next);
  };
  const count = Object.keys(draft.filters).length;
  const dirty = draft.search !== query.search || JSON.stringify(draft.filters) !== JSON.stringify(query.filters);
  const catalogStatus = descriptor?.freshness === "stale" ? "Showing saved voices while refreshing" : descriptor?.freshness === "miss" ? "Showing live voices while the catalog loads" : "";
  const status = dirty ? "Unapplied changes" : loading ? (result ? "Updating voices…" : "Loading voices…") : error ? "Couldn’t update results" : applied ? "Results updated" : refreshMessage || catalogStatus;
  return <Dialog open onOpenChange={open => { if (!open) onClose(); }}>
    <DialogContent onCloseAutoFocus={event => { event.preventDefault(); onReturnFocus(); }} className="flex h-[min(42rem,calc(100dvh-2rem))] max-h-[calc(100dvh-2rem)] flex-col gap-0 overflow-hidden p-0 sm:max-w-3xl">
      <DialogHeader className="shrink-0 flex-row flex-wrap items-baseline gap-x-4 gap-y-1 py-4 pr-12 pl-5 text-left sm:pl-6">
        <DialogTitle>Choose a voice</DialogTitle>
        {scope.provider === "soniox" && <a className="text-sm underline" href="https://console.soniox.com/" target="_blank" rel="noreferrer">Listen in Soniox Console</a>}
        {scope.provider === "assemblyai" && <a className="text-sm underline" href="https://www.assemblyai.com/dashboard/text-to-speech/voices" target="_blank" rel="noreferrer">Listen in AssemblyAI voice library</a>}
        <DialogDescription>{descriptor ? `${descriptor.providerName} · ${descriptor.modelName}` : "Loading voice catalog…"}</DialogDescription>
      </DialogHeader>
      <div className="min-h-0 flex-1 overflow-y-auto">
        <form onSubmit={event => { event.preventDefault(); if (dirty) { setApplied(true); changeQuery({ ...draft, cursor: null }); } }} className="flex flex-col gap-3 border-y bg-muted/30 px-5 py-3 sm:px-6">
          <div className="flex flex-wrap gap-2">
            {descriptor?.search !== false && <div className="relative min-w-0 flex-1 basis-full sm:basis-0"><Search aria-hidden="true" className="absolute top-2 left-3 size-4 text-muted-foreground" />
              <Input aria-label="Search voices" type="search" className="h-8 pl-9 text-xs md:text-xs" placeholder="Search voices" value={draft.search} onChange={event => setDraft({ ...draft, search: event.target.value })} /></div>}
            {descriptor?.cached && client.refresh && <Button type="button" variant="outline" size="sm" disabled={refreshing} onClick={async () => {
              setRefreshing(true);
              try {
                const status = await client.refresh!(scope);
                setRefreshMessage(status === "fresh" ? "Voices checked recently" : "Voice refresh queued");
                changeQuery({ ...query, cursor: null });
              } catch { setRefreshMessage("Couldn’t refresh voices"); }
              finally { setRefreshing(false); }
            }}>Refresh voices</Button>}
            {!!descriptor?.filters.length && <Button type="button" size="sm" className="text-xs" variant="outline" aria-expanded={showFilters} aria-controls={`${id}-filters`} onClick={() => setShowFilters(!showFilters)}>
              <SlidersHorizontal className="size-4" />Filters{count ? ` (${count})` : ""}</Button>}
            {descriptor && (descriptor.search || descriptor.filters.length > 0) && <Button type="submit" size="sm" className="text-xs" variant="outline" disabled={!dirty}>{descriptor.filters.length ? "Apply filters" : "Search"}</Button>}
          </div>
          {showFilters && <div id={`${id}-filters`} className="grid grid-cols-1 gap-4 pt-1 sm:grid-cols-3">{descriptor?.filters.map(filter => <VoiceFilterControl key={filter.key} filter={filter} value={draft.filters[filter.key]}
            onChange={value => { const filters = { ...draft.filters }; if (value === undefined) delete filters[filter.key]; else filters[filter.key] = value; setDraft({ ...draft, filters }); }} />)}</div>}
          <div className={status || count || draft.search ? "flex min-h-5 flex-wrap items-center gap-x-4 gap-y-1" : "sr-only"}>
            <span role="status" className="text-xs text-muted-foreground">{status}</span>
            {(count > 0 || draft.search) && <Button type="button" variant="link" className="ml-auto h-auto p-0 text-xs" onClick={() => setDraft({ search: "", filters: {} })}>Clear filters and search</Button>}
          </div>
        </form>
        <div aria-busy={loading} className="min-h-56">
          {error ? <div role="alert" className="space-y-3 px-5 py-6 sm:px-6"><p className="font-medium">Couldn’t load voices</p>
            <Button variant="outline" onClick={() => { setError(false); setResult(undefined); setQuery({ ...query, cursor: null }); setRetry(retry + 1); }}>Retry</Button></div>
          : loading && !query.cursor ? <div className="divide-y" aria-label="Loading voices">{[0, 1, 2, 3, 4].map(row => <div key={row} className="flex items-start gap-3 px-5 py-3 sm:px-6">
              <Skeleton className="mt-0.5 size-4 rounded-full" /><span className="flex-1 space-y-2"><Skeleton className="h-4 w-40 max-w-full" /><Skeleton className="h-3 w-64 max-w-full" /></span></div>)}</div>
          : <>
            {page?.voices.length ? <RadioGroup aria-label="Voices" value={selected?.id ?? ""} className="gap-0 divide-y" onValueChange={value => setDraftSelection(page.voices.find(voice => voice.id === value))}>
              {page.voices.map((voice, index) => {
                const rowPreview = preview?.id === voice.id ? preview.status : undefined;
                const activePreview = rowPreview === "loading" || rowPreview === "playing";
                return <div key={voice.id} className={`flex min-w-0 items-center gap-2 px-5 transition-colors sm:px-6 ${selected?.id === voice.id ? "bg-primary/10" : "hover:bg-muted/60"}`}>
                  <label htmlFor={`${id}-${index}`} className="flex min-w-0 flex-1 cursor-pointer items-start gap-3 py-2.5">
                    <RadioGroupItem id={`${id}-${index}`} value={voice.id} className="mt-1" aria-label={`${voice.name}${voice.id !== voice.name ? ` · ${voice.id}` : ""}`} aria-describedby={`${id}-${index}-details`} />
                    <span id={`${id}-${index}-details`} className="min-w-0 flex-1 space-y-1">
                      <span className="flex flex-wrap items-center gap-x-3 gap-y-1"><span className="font-medium wrap-anywhere">{voice.name}</span>
                        {!!voice.attributes.length && <span className="flex flex-wrap gap-1">{voice.attributes.map(attribute => <Badge variant="secondary" className="rounded-sm px-1.5 py-0 font-normal" key={attribute.key} title={attribute.label}>{attribute.value}</Badge>)}</span>}
                        {current?.id === voice.id && <span className="ml-auto shrink-0 text-xs text-muted-foreground">Current</span>}</span>
                      {voice.description && <span className="block text-sm text-muted-foreground">{voice.description}</span>}
                      {voice.id !== voice.name && <span className="block break-all text-xs text-muted-foreground/85 dark:text-muted-foreground/70">ID: {voice.id}</span>}
                      {rowPreview === "error" && <span role="status" className="block text-xs text-muted-foreground">Preview unavailable for this voice.</span>}
                    </span>
                  </label>
                  {canPreview && <Button type="button" variant="ghost" size="icon"
                    aria-label={`${activePreview ? "Pause" : "Play"} preview for ${voice.name}`}
                    aria-busy={rowPreview === "loading"} onClick={() => togglePreview(voice)}>
                    {rowPreview === "loading" ? <Skeleton className="size-4" /> : activePreview ? <Pause /> : <Play />}
                  </Button>}
                </div>;
              })}
            </RadioGroup> : <div className="space-y-2 px-5 py-8 sm:px-6"><p className="font-medium">No voices found</p><p className="text-sm text-muted-foreground">Try a different search or clear your filters.</p></div>}
            {page?.nextCursor && <div className="px-5 py-3 sm:px-6"><Button variant="outline" className="w-full" disabled={loading || dirty} onClick={() => changeQuery({ ...query, cursor: page.nextCursor })}>{loading ? "Loading voices…" : "Load more voices"}</Button></div>}
            {result?.limited && <p className="px-5 py-3 text-sm text-muted-foreground sm:px-6">Refine your search to see more voices.</p>}
          </>}
        </div>
      </div>
      {canPreview && <audio ref={player} hidden preload="none" onEnded={() => setPreview(current => current && { ...current, status: "paused" })}
        onError={() => setPreview(current => current && { ...current, status: "error" })} />}
      <div className="flex shrink-0 flex-wrap items-center justify-between gap-3 border-t bg-background px-5 py-4 sm:px-6">
        <p className="min-w-0 text-sm">{selected ? <><span className="text-muted-foreground">Selected: </span><span className="font-medium wrap-anywhere">{selected.name}</span></> : <span className="text-muted-foreground">No voice selected</span>}</p>
        <div className="ml-auto flex gap-2"><Button variant="outline" onClick={onClose}>Cancel</Button><Button disabled={!selected || selected.id === current?.id} onClick={() => { if (selected) onSelect(selected.id, selected); }}>Use voice</Button></div>
      </div>
    </DialogContent>
  </Dialog>;
}
