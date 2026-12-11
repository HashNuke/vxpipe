import { Pencil, PhoneForwarded, Plus, Trash2, Braces } from "lucide-react";
import { useRef, useState } from "react";
import { Badge } from "../components/ui/badge";
import { IssueAnchor } from "./issue-anchor";
import { editSource } from "./editSource";
import { KeypadActionModal } from "./keypad-action-modal";
import { Button } from "../components/ui/button";
import { keyAvailable, keypadKeys, missingPresser, presserLabel, selectablePressers, type KeypadAction } from "./keypad-actions";
import { effectiveParticipantName } from "./participant-names";
import type { SourceDocument, SourceIssue } from "./types";

type Props = {
  issues?: SourceIssue[]; document: SourceDocument; participantKey: string; onChange: (updated: SourceDocument) => void;
};

export function KeypadSection({ document, participantKey, onChange, issues = [] }: Props) {
  const owner = document.source.participants[participantKey];
  const human = owner?.type === "human";
  const stored = owner?.keypad_actions;
  const rows = Array.isArray(stored) ? stored : [];
  const path = ["participants", participantKey, "keypad_actions"];
  const actions = rows.filter(editableRow);
  const pressers = selectablePressers(document, participantKey);
  const canAdd = pressers.some(presser => keypadKeys.some(key => keyAvailable(actions, presser, key)));
  const presserRank = (presser: string) => presser === "caller" ? 0 : presser === participantKey ? 1 : 2;
  const sorted = [...actions].sort((a, b) => presserRank(a.pressed_by) - presserRank(b.pressed_by)
    || a.pressed_by.localeCompare(b.pressed_by) || keypadKeys.indexOf(a.key) - keypadKeys.indexOf(b.key));
  const [modal, setModal] = useState<number | "add" | null>(null);
  const editing = typeof modal === "number" ? rows[modal] : undefined;
  const opener = useRef<HTMLButtonElement>(null);

  function change(original?: number, updated?: KeypadAction) {
    const next = [...rows];
    if (original !== undefined) next.splice(original, 1, ...(updated ? [updated] : []));
    else if (updated) next.push(updated);
    onChange(editSource(document, source => {
      const participant = source.participants[participantKey]!;
      if (next.length) participant.keypad_actions = next;
      else delete participant.keypad_actions;
    }));
  }
  function open(button: HTMLButtonElement, editing: number | "add") {
    opener.current = button;
    setModal(editing);
  }
  return <section aria-label="Keypad" className="space-y-3">
    <div className="flex items-center justify-between gap-3">
      <h3 className="text-sm font-semibold">Keypad</h3>
      {!document.readOnly && <Button size="sm" variant="secondary" disabled={!canAdd || (stored !== undefined && !Array.isArray(stored))} onClick={event => open(event.currentTarget, "add")}>
        <Plus />Add
      </Button>}
    </div>
    {stored !== undefined && !Array.isArray(stored) && <IssueAnchor path={path} issues={issues}>Edit the keypad actions in Participant JSON.</IssueAnchor>}
    {rows.map((row, index) => !editableRow(row) && <IssueAnchor key={index} path={[...path, String(index)]} issues={issues} className="rounded-md border p-3">
      <div className="flex items-center justify-between text-sm">Keypad action {index + 1}
        {!document.readOnly && <Button variant="ghost" size="icon-sm" aria-label={`Delete keypad action ${index + 1}`} onClick={() => change(index)}><Trash2 /></Button>}
      </div>
    </IssueAnchor>)}
    {!rows.length && (stored === undefined || Array.isArray(stored)) && <p className="rounded-md border border-dashed p-6 text-center text-sm text-muted-foreground">
      {human ? "Assign a key to let the caller or staff member transfer the call to an agent."
        : "Assign a key to let the caller transfer the call or set a boolean variable."}
    </p>}
    {sorted.map(action => {
      const { key } = action;
      const presser = presserLabel(document.source, participantKey, action.pressed_by);
      const variable = action.type === "variable";
      const Icon = variable ? Braces : PhoneForwarded;
      const label = variable ? [action.section, ...action.path].join(".") : effectiveParticipantName(document.source, action.participant);
      const index = rows.indexOf(action);
      return <IssueAnchor key={index} path={[...path, String(index)]} issues={issues} className="rounded-md border border-border/70 bg-card px-3 py-2">
        <div className="flex min-h-7 items-center justify-between gap-3">
          <div className="flex items-center gap-2"><span className="text-sm font-semibold">Key {key}</span><Badge variant="secondary">{presser}</Badge></div>
          {!document.readOnly && <div className="flex gap-1">
            <Button size="icon-sm" variant="ghost" aria-label={`Edit ${presser} key ${key}`} onClick={event => open(event.currentTarget, index)}><Pencil /></Button>
            <Button size="icon-sm" variant="ghost" aria-label={`Delete ${presser} key ${key}`} onClick={() => change(index)}><Trash2 /></Button>
          </div>}
        </div>
        <p className="flex items-start gap-2 pb-1 text-sm"><Icon aria-label={variable ? "Variable" : "Transfer"} role="img" className="mt-0.5 size-4 shrink-0 text-muted-foreground" />
          <span className="min-w-0 wrap-anywhere">{label}</span>
        </p>
        {missingPresser(document.source, action.pressed_by) && <p className="text-xs text-destructive">Missing participant.</p>}
      </IssueAnchor>;
    })}
    {modal !== null && <KeypadActionModal document={document} participantKey={participantKey} actions={actions}
      issues={modal === "add" ? [] : issues.filter(issue => path.every((part, i) => issue.path[i] === part) && issue.path[3] === String(modal))}
      editing={editing} onClose={() => setModal(null)}
      returnFocus={() => opener.current?.focus()} onSave={action => {
        change(modal === "add" ? undefined : modal, action);
        setModal(null);
      }} />}
  </section>;
}

// Source JSON may predate validation. Keep malformed rows addressable by source index.
function editableRow(row: KeypadAction) {
  return row && typeof row.key === "string" && typeof row.pressed_by === "string" &&
    (row.type === "transfer" ? typeof row.participant === "string" :
      row.type === "variable" && typeof row.section === "string" && Array.isArray(row.path) && row.path.every(part => typeof part === "string"));
}
