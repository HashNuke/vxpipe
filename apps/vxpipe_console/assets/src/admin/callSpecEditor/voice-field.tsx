import { useEffect, useId, useMemo, useRef, useState } from "react";
import { AudioLines, ChevronRight } from "lucide-react";
import { Button } from "../components/ui/button";
import { Label } from "../components/ui/label";
import { Skeleton } from "../components/ui/skeleton";
import type { Voice, VoiceCatalogClient, VoiceScope } from "../voiceCatalog";
import { useIssueField } from "./issue-context";
import type { SourceIssue } from "./types";
import { VoicePicker } from "./voice-picker";

type Props = VoiceScope & { languages?: string[]; filterLanguages?: string[]; client: VoiceCatalogClient; value: string; onChange: (id: string) => void; path: string[]; issues?: SourceIssue[]; disabled?: boolean };
export function VoiceField({ languages = [], filterLanguages, client, provider, model, capability, credential_name = "default", value, onChange, path, issues, disabled }: Props) {
  const id = useId();
  const trigger = useRef<HTMLButtonElement>(null);
  const { ref, errors } = useIssueField(path, issues);
  const scope = useMemo(() => ({ provider, model, capability, credential_name }), [provider, model, capability, credential_name]);
  const identity = JSON.stringify([provider, model, capability, credential_name, value]);
  const [resolved, setResolved] = useState<{ client: VoiceCatalogClient; identity: string; voice: Voice | null; failed?: boolean }>();
  const result = resolved?.client === client && resolved.identity === identity ? resolved : undefined;
  const [open, setOpen] = useState(false);
  useEffect(() => {
    if (!value || result) return;
    const controller = new AbortController();
    client.get(scope, value, controller.signal).then(voice => {
      if (!controller.signal.aborted) setResolved({ client, identity, voice });
    }).catch(() => { if (!controller.signal.aborted) setResolved({ client, identity, voice: null, failed: true }); });
    return () => controller.abort();
  }, [client, scope, value, identity, result]);
  const voice = result?.voice;
  const preferred = provider === "mistral" ? languages.map(code => code.split("-")[0]!.toLowerCase()) : [];
  const locales = voice?.attributes.find(attribute => attribute.key === "language")?.value;
  const mismatch = preferred.length > 0 && locales && !locales.split(", ").some(locale => preferred.includes(locale.split("-")[0]!.toLowerCase()));
  const savedName = result?.failed ? "Saved voice" : value;
  const loading = !!value && !result;
  const name = loading ? "Loading voice details…" : voice?.name || savedName || "Choose voice";
  // Voice type is a catalog grouping, not a property of how the voice sounds.
  const details = voice?.attributes.filter(attribute => attribute.key !== "type").slice(0, 3).map(attribute => attribute.value).join(" · ");
  return <div ref={ref} tabIndex={-1} data-field-path={JSON.stringify(path)} className="space-y-1.5 outline-none">
    <Label htmlFor={id} className="text-xs text-muted-foreground">Voice</Label>
    <Button ref={trigger} id={id} variant="outline" className="h-auto min-h-10 w-full justify-start gap-3 py-2 text-left" disabled={disabled}
      aria-label={`Voice: ${name}`} aria-haspopup="dialog" aria-invalid={errors.length > 0} aria-describedby={errors.length ? `${id}-errors` : undefined} onClick={() => setOpen(true)}>
      <AudioLines className="size-4 shrink-0 text-muted-foreground" />
      {loading ? <span aria-hidden="true" className="min-w-0 flex-1 space-y-1.5"><Skeleton className="h-4 w-32 max-w-full" /><Skeleton className="h-3 w-20 max-w-full" /></span>
      : <span className="min-w-0 flex-1"><span className="block truncate">{name}</span>
        {details && <span data-voice-summary-details className="block truncate text-xs leading-4 font-normal text-muted-foreground">{details}</span>}
      </span>}<span className="text-xs text-muted-foreground">Change</span><ChevronRight className="size-4" />
    </Button>
    {mismatch && <p className="text-xs text-muted-foreground">Voice language ({locales}) differs from your conversation languages.</p>}
    {result?.failed && <p className="text-xs text-muted-foreground">Couldn’t load voice details. <button type="button" aria-label="Retry voice details" className="underline underline-offset-4" onClick={() => setResolved(undefined)}>Retry</button></p>}
    {!result?.failed && voice === null && value && <p className="text-xs text-muted-foreground">Saved voice. Its details aren’t available in this catalog.</p>}
    {!!errors.length && <div id={`${id}-errors`} className="text-xs text-destructive">{errors.map((issue, index) => <p key={index}>{issue.reason}</p>)}</div>}
    {open && <VoicePicker initialLanguage={preferred.find(code => !filterLanguages || filterLanguages.includes(code))} key={identity} client={client} scope={scope} current={voice ?? (value ? { id: value, name, attributes: [] } : undefined)}
      onReturnFocus={() => trigger.current?.focus()} onClose={() => setOpen(false)} onSelect={(voiceId, details) => {
        if (details) setResolved({ client, identity: JSON.stringify([provider, model, capability, credential_name, voiceId]), voice: details });
        onChange(voiceId);
        setOpen(false);
      }} />}
  </div>;
}
