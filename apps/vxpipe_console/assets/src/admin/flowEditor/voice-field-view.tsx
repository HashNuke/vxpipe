import { useId, useState, type ReactNode } from "react";
import { AudioLines, ChevronRight } from "lucide-react";
import { Button } from "../components/ui/button";
import { Label } from "../components/ui/label";
import { Skeleton } from "../components/ui/skeleton";
import { useIssueField } from "./issue-context";
import type { SourceIssue } from "./types";

type Props = {
  path: string[];
  issues?: SourceIssue[];
  disabled?: boolean;
  name: string;
  details?: string;
  hasValue: boolean;
  loading: boolean;
  unavailable?: boolean;
  mismatchedLanguages?: string;
  failure?: { kind: "summary" | "details"; retry: () => void };
  renderPicker: (actions: { onReturnFocus: () => void; onClose: () => void }) => ReactNode;
};

export function VoiceFieldView({
  path, issues, disabled, name, details, hasValue, loading, unavailable, mismatchedLanguages, failure, renderPicker,
}: Props) {
  const [trigger, setTrigger] = useState<HTMLButtonElement | null>(null);
  const id = useId();
  const { ref, errors } = useIssueField(path, issues);
  return <div ref={ref} tabIndex={-1} data-field-path={JSON.stringify(path)} className="space-y-1.5 outline-none">
    <Label htmlFor={id} className="text-xs text-muted-foreground">Voice</Label>
    <Button id={id} variant="outline" className="h-auto min-h-10 w-full justify-start gap-3 py-2 text-left" disabled={disabled}
      aria-label={`Voice: ${name}`} aria-haspopup="dialog" aria-invalid={errors.length > 0} aria-describedby={errors.length ? `${id}-errors` : undefined} onClick={event => setTrigger(event.currentTarget)}>
      <AudioLines className="size-4 shrink-0 text-muted-foreground" />
      {loading ? <span aria-hidden="true" className="min-w-0 flex-1 space-y-1.5"><Skeleton className="h-4 w-32 max-w-full" /><Skeleton className="h-3 w-20 max-w-full" /></span>
      : <span className="min-w-0 flex-1"><span className="block truncate">{name}</span>
        {details && <span data-voice-summary-details className="block truncate text-xs leading-4 font-normal text-muted-foreground">{details}</span>}
      </span>}{hasValue && <span className="text-xs text-muted-foreground">Change</span>}<ChevronRight className="size-4 shrink-0 text-muted-foreground" />
    </Button>
    {mismatchedLanguages && <p className="text-xs text-muted-foreground">Voice language ({mismatchedLanguages}) differs from your conversation languages.</p>}
    {failure?.kind === "summary" && <p className="text-xs text-muted-foreground">Voice summaries are unavailable. <button type="button" aria-label="Retry voice summaries" className="underline underline-offset-4" onClick={failure.retry}>Retry</button></p>}
    {failure?.kind === "details" && <p className="text-xs text-muted-foreground">Couldn’t load voice details. <button type="button" aria-label="Retry voice details" className="underline underline-offset-4" onClick={failure.retry}>Retry</button></p>}
    {!failure && unavailable && !loading && <p className="text-xs text-muted-foreground">Choose another voice from this catalog.</p>}
    {!!errors.length && <div id={`${id}-errors`} className="text-xs text-destructive">{errors.map((issue, index) => <p key={index}>{issue.reason}</p>)}</div>}
    {trigger && renderPicker({ onReturnFocus: () => trigger.focus(), onClose: () => setTrigger(null) })}
  </div>;
}
