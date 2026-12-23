import { Phone, Voicemail } from "lucide-react";
import { Input } from "../components/ui/input";
import { Field, ChoiceField, type Choice } from "./editor-fields";
import type { SourceIssue } from "./types";

export type PhoneRoute = {
  number: string;
  seconds: number;
  waitSound: string;
  fallback: string;
  alternatives: (Choice & ({ kind: "phone"; seconds: number } | { kind: "agent" }))[];
  onFallback: (value: string) => void;
};

type HandlerProps = {
  choices: Choice[];
  handler: string;
  path: string[];
  issues?: SourceIssue[];
  hint?: string;
  readOnly: boolean;
  onHandler: (value: string) => void;
  phone?: PhoneRoute;
};

export function EntryHandlerView({ choices, handler, path, issues, hint, readOnly, onHandler, phone }: HandlerProps) {
  const field = <ChoiceField label="Handled by" path={path} issues={issues} value={handler}
    choices={choices} onChange={onHandler} disabled={readOnly} hint={phone ? undefined : hint} />;
  if (!phone) return field;

  const fallbackPath = ["incoming_call", "phone_handler", "fallback"];
  const backup = phone.alternatives.find(item => item.value === phone.fallback);
  const missing = phone.fallback && (!backup || backup.disabled);
  const problems = missing && !issues?.some(issue => issue.path.join(".") === fallbackPath.join("."))
    ? [{ code: "invalid_flow", path: fallbackPath, reason: "This destination is unavailable. Choose another backup or end the call." }]
    : issues;
  return <div className="space-y-4">
    <div className="space-y-2">
      {field}
      <div className="flex items-start gap-2 rounded-md border border-border bg-muted/40 p-3 text-xs">
        <Phone aria-hidden className="mt-0.5 size-4 shrink-0 text-muted-foreground" />
        <div className="min-w-0 space-y-1">
          <div className="font-medium tabular-nums wrap-anywhere">{phone.number}</div>
          <div className="text-muted-foreground">{phone.seconds} seconds · {phone.waitSound}</div>
        </div>
      </div>
    </div>
    <ChoiceField label="If unanswered" path={fallbackPath} issues={problems} value={phone.fallback}
      choices={[{ value: "", label: "End call" }, ...phone.alternatives]}
      disabled={readOnly} onChange={phone.onFallback}
      hint={missing ? undefined : backup?.kind === "phone"
        ? `Ring for ${backup.seconds} seconds. If nobody answers, the call ends.`
        : backup ? "The agent takes the call if the first person is busy or unavailable."
          : "The call ends if the line is busy or nobody answers."} />
    <p className="flex items-start gap-2 text-xs leading-relaxed text-muted-foreground">
      <Voicemail aria-hidden className="mt-0.5 size-4 shrink-0" />
      Phone calls connect on answer, including voicemail. Set each person’s ring time in their Connection tab.
    </p>
  </div>;
}

export type RingProps = {
  participantKey: string;
  value?: number;
  transferLimit?: number;
  issues?: SourceIssue[];
  readOnly?: boolean;
  onChange: (value?: number) => void;
};

export function RingDurationField({ participantKey, value, transferLimit = 30000, issues, readOnly, onChange }: RingProps) {
  const path = ["participants", participantKey, "connection", "ring_timeout_ms"];
  const invalid = value !== undefined && (!Number.isFinite(value) || !Number.isInteger(value / 1000) || value < 5000 || value > 60000);
  const problems = invalid && !issues?.some(issue => issue.path.join(".") === path.join("."))
    ? [{ code: "invalid_flow", path, reason: "Enter a whole number from 5 to 60 seconds." }]
    : issues;
  return <Field label="Ring for" path={path} disabled={readOnly} issues={problems}
    hint={`Applies whenever this person is called. Transfers have ${transferLimit / 1000} seconds total, including setup and acceptance.`}>
    {control => <div className="flex items-center gap-2">
      <Input {...control} className="w-24" type="number" min={5} max={60} step={1} placeholder="30"
        value={value === undefined || !Number.isFinite(value) ? "" : value / 1000}
        onChange={event => onChange(event.target.value === "" ? undefined : Number(event.target.value) * 1000)} />
      <span className="text-sm text-muted-foreground">seconds</span>
    </div>}
  </Field>;
}
