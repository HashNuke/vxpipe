import { CircleAlert, Pencil, PhoneForwarded, Plus, Trash2, Braces } from "lucide-react";
import { useRef, useState } from "react";
import { Badge } from "../components/ui/badge";
import { editSource } from "./editSource";
import { KeypadActionModal } from "./keypad-action-modal";
import { Button } from "../components/ui/button";
import { keyAvailable, keypadKeys, missingPresser, presserLabel, selectablePressers, transferTargetIssue, variableTargetIssue, type KeypadAction } from "./keypad-actions";
import { effectiveParticipantName } from "./participant-names";
import type { SourceDocument } from "./types";

type Props = {
  document: SourceDocument; participantKey: string; onChange: (updated: SourceDocument) => void;
};

export function KeypadSection({ document, participantKey, onChange }: Props) {
  const owner = document.source.participants[participantKey];
  const human = owner?.type === "human";
  const actions = owner?.keypad_actions ?? [];
  const pressers = selectablePressers(document, participantKey);
  const canAdd = pressers.some(presser => keypadKeys.some(key => keyAvailable(actions, presser, key)));
  const presserRank = (presser: string) => presser === "caller" ? 0 : presser === participantKey ? 1 : 2;
  const sorted = [...actions].sort((a, b) => presserRank(a.pressed_by) - presserRank(b.pressed_by)
    || a.pressed_by.localeCompare(b.pressed_by) || keypadKeys.indexOf(a.key) - keypadKeys.indexOf(b.key));
  const [modal, setModal] = useState<KeypadAction | "add" | null>(null);
  const opener = useRef<HTMLButtonElement>(null);

  function change(original?: KeypadAction, updated?: KeypadAction) {
    const next = actions.filter(action => !original || action.key !== original.key || action.pressed_by !== original.pressed_by);
    if (updated) next.push(updated);
    onChange(editSource(document, source => {
      const participant = source.participants[participantKey]!;
      if (next.length) participant.keypad_actions = next;
      else delete participant.keypad_actions;
    }));
  }
  function open(button: HTMLButtonElement, editing: KeypadAction | "add") {
    opener.current = button;
    setModal(editing);
  }
  return <section aria-label="Keypad" className="space-y-3">
    <div className="flex items-center justify-between gap-3">
      <h3 className="text-sm font-semibold">Keypad</h3>
      {!document.readOnly && <Button size="sm" variant="secondary" disabled={!canAdd} onClick={event => open(event.currentTarget, "add")}>
        <Plus />Add
      </Button>}
    </div>
    {!actions.length && <p className="rounded-md border border-dashed p-6 text-center text-sm text-muted-foreground">
      {human ? "Assign a key to let the caller or staff member transfer the call to an agent."
        : "Assign a key to let the caller transfer the call or set a boolean variable."}
    </p>}
    {sorted.map(action => {
      const { key } = action;
      const presser = presserLabel(document.source, participantKey, action.pressed_by);
      const variable = action.type === "variable";
      const Icon = variable ? Braces : PhoneForwarded;
      const label = variable ? [action.section, ...action.path].join(".") : effectiveParticipantName(document.source, action.participant);
      const issue = missingPresser(document.source, action.pressed_by) ? "Missing participant."
        : variable ? variableTargetIssue(document, participantKey, action)
        : transferTargetIssue(document, participantKey, action.participant);
      return <div key={`${action.pressed_by}-${key}`} className="rounded-md border border-border/70 bg-card px-3 py-2">
        <div className="flex min-h-7 items-center justify-between gap-3">
          <div className="flex items-center gap-2"><span className="text-sm font-semibold">Key {key}</span><Badge variant="secondary">{presser}</Badge></div>
          {!document.readOnly && <div className="flex gap-1">
            <Button size="icon-sm" variant="ghost" aria-label={`Edit ${presser} key ${key}`} onClick={event => open(event.currentTarget, action)}><Pencil /></Button>
            <Button size="icon-sm" variant="ghost" aria-label={`Delete ${presser} key ${key}`} onClick={() => change(action)}><Trash2 /></Button>
          </div>}
        </div>
        <p className="flex items-start gap-2 pb-1 text-sm"><Icon aria-label={variable ? "Variable" : "Transfer"} role="img" className="mt-0.5 size-4 shrink-0 text-muted-foreground" />
          <span className="min-w-0 wrap-anywhere">{label}</span>
        </p>
        {issue && <p className="mt-1 flex items-start gap-2 text-xs text-destructive"><CircleAlert className="size-3.5 shrink-0" />{issue}</p>}
      </div>;
    })}
    {modal && <KeypadActionModal document={document} participantKey={participantKey} actions={actions}
      editing={modal === "add" ? undefined : modal} onClose={() => setModal(null)}
      returnFocus={() => opener.current?.focus()} onSave={action => {
        change(modal === "add" ? undefined : modal, action);
        setModal(null);
      }} />}
  </section>;
}

