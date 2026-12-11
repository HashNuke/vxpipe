import { CircleAlert, Pencil, PhoneForwarded, Plus, Trash2, Braces } from "lucide-react";
import { Button } from "../components/ui/button";
import { keypadKeys, variableTargetIssue, type KeypadActions, type KeypadKey } from "./keypad-actions";
import { effectiveParticipantName } from "./participant-names";
import type { SourceDocument } from "./types";

type Props = {
  document: SourceDocument; participantKey: string; actions: KeypadActions;
  onAdd: () => void; onEdit: (key: KeypadKey) => void; onDelete: (key: KeypadKey) => void;
};

export function KeypadSection({ document, participantKey, actions, onAdd, onEdit, onDelete }: Props) {
  const agent = document.source.participants[participantKey];
  const keys = keypadKeys.filter(key => actions[key]);
  return <section aria-label="Keypad" className="space-y-3">
    <div className="flex items-center justify-between gap-3">
      <h3 className="text-sm font-semibold">Keypad</h3>
      {!document.readOnly && <Button size="sm" variant="secondary" disabled={keys.length === keypadKeys.length} onClick={onAdd}>
        <Plus />Add
      </Button>}
    </div>
    {!keys.length && <p className="rounded-md border border-dashed p-6 text-center text-sm text-muted-foreground">
      Assign a key to let the caller transfer the call or set a yes/no variable.
    </p>}
    {keys.map(key => {
      const action = actions[key]!;
      const variable = action.type === "variable";
      const Icon = variable ? Braces : PhoneForwarded;
      const label = variable ? [action.section, ...action.path].join(".") : effectiveParticipantName(document.source, action.participant);
      const issue = variable ? variableTargetIssue(document, participantKey, action)
        : !Object.hasOwn(document.source.participants, action.participant) ? "Missing participant."
        : agent?.type === "agent" && agent.transfers?.includes(action.participant) ? undefined : "Destination removed from Transfers.";
      return <div key={key} className="rounded-md border border-border/70 bg-card px-3 py-2">
        <div className="flex min-h-7 items-center justify-between gap-3">
          <span className="text-sm font-semibold">Key {key}</span>
          {!document.readOnly && <div className="flex gap-1">
            <Button size="icon-sm" variant="ghost" aria-label={`Edit key ${key}`} onClick={() => onEdit(key)}><Pencil /></Button>
            <Button size="icon-sm" variant="ghost" aria-label={`Delete key ${key}`} onClick={() => onDelete(key)}><Trash2 /></Button>
          </div>}
        </div>
        <p className="flex items-start gap-2 pb-1 text-sm"><Icon aria-label={variable ? "Variable" : "Transfer"} role="img" className="mt-0.5 size-4 shrink-0 text-muted-foreground" />
          <span className="min-w-0 wrap-anywhere">{label}</span>
        </p>
        {issue && <p className="mt-1 flex items-start gap-2 text-xs text-destructive"><CircleAlert className="size-3.5 shrink-0" />{issue}</p>}
      </div>;
    })}
  </section>;
}

