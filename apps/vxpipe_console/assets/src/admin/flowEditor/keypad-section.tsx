import { record, type ObjectValue } from "./validationFields";
import { Pencil, PhoneForwarded, Plus, Trash2, Braces } from "lucide-react";
import { useRef, useState } from "react";
import { Badge } from "../components/ui/badge";
import { ensureEntry, pruneEntry } from "./entry-settings";
import { IssueAnchor } from "./issue-anchor";
import { editSource } from "./editSource";
import { KeypadActionModal } from "./keypad-action-modal";
import { Button } from "../components/ui/button";
import { keyAvailable, keypadKeys, keypadRows, presserLabel, selectablePressers, type KeypadAction, type KeypadKey } from "./keypad-actions";
import { effectiveParticipantName } from "./participant-names";
import type { SourceDocument, SourceIssue } from "./types";

type Props = {
  issues?: SourceIssue[]; document: SourceDocument; participantKey: string; onChange: (updated: SourceDocument) => void;
};

export function KeypadSection({ document, participantKey, onChange, issues = [] }: Props) {
  const owner = document.flowDefinition.participants[participantKey];
  const entry = participantKey === "__entry__";
  const human = owner?.type === "human";
  const stored = owner?.keypad_actions;
  const rows = keypadRows(stored);
  type Row = typeof rows[number];
  const path = ["participants", participantKey, "keypad_actions"];
  const pressers = selectablePressers(document, participantKey);
  const canAdd = pressers.some(presser => keypadKeys.some(key => keyAvailable(rows, presser, key)));
  const [modal, setModal] = useState<Row | "add" | null>(null);
  const editing = modal && modal !== "add" ? editableAction(modal) : undefined;
  const opener = useRef<HTMLButtonElement>(null);

  function change(original?: Row, updated?: KeypadAction) {
    onChange(editSource(document, flowDefinition => {
      const participant = entry ? ensureEntry(flowDefinition) : flowDefinition.participants[participantKey]!;
      const groups = participant.keypad_actions ?? {};
      if (original) {
        const sourceGroups: ObjectValue = groups;
        const group = sourceGroups[original.pressed_by];
        if (record(group)) {
          delete group[original.key];
          if (!Object.keys(group).length) delete sourceGroups[original.pressed_by];
        }
      }
      if (updated) {
        const { pressed_by, key, ...target } = updated;
        (groups[pressed_by] ??= {})[key] = target;
      }
      if (Object.keys(groups).length) participant.keypad_actions = groups;
      else {
        delete participant.keypad_actions;
        if (entry && flowDefinition.participants.__entry__) {
          delete flowDefinition.participants.__entry__.wait_for_key_ms;
          delete flowDefinition.participants.__entry__.on_no_key;
          pruneEntry(flowDefinition);
        }
      }
    }));
  }
  function open(button: HTMLButtonElement, editing: Row | "add") {
    opener.current = button;
    setModal(editing);
  }
  const invalid = stored !== undefined && !record(stored);
  const invalidPressers = record(stored) ? Object.entries(stored)
    .filter(([presser, group]) => !record(group) || !pressers.some(name => name === presser))
    .map(([presser]) => presser) : [];
  return <KeypadSectionView {...{ path, entry, human, issues, invalid, invalidPressers }}
    readOnly={document.readOnly} canAdd={canAdd && !invalid} onAdd={button => open(button, "add")}
    rows={rows.map(row => {
      const action = editableAction(row);
      return {
        key: row.key,
        pressedBy: row.pressed_by,
        remove: () => change(row),
        action: action && {
          presser: presserLabel(action.pressed_by),
          variable: action.type === "variable",
          label: action.type === "variable" ? [action.section, ...action.path].join(".") : effectiveParticipantName(document.flowDefinition, action.participant),
          edit: button => open(button, row),
        },
      };
    })}
    dialog={modal !== null && <KeypadActionModal document={document} participantKey={participantKey} actions={rows}
      issues={modal === "add" ? [] : issues.filter(issue => path.every((part, i) => issue.path[i] === part) && issue.path[3] === modal.pressed_by && issue.path[4] === modal.key)}
      editing={editing} onClose={() => setModal(null)}
      returnFocus={() => opener.current?.focus()} onSave={action => {
        change(modal === "add" ? undefined : modal, action);
        setModal(null);
      }} />}
  />;
}

export function KeypadSectionView({ path, entry, human, issues, invalid, invalidPressers, readOnly, canAdd, onAdd, rows, dialog }: {
  path: string[];
  entry: boolean;
  human: boolean;
  issues: SourceIssue[];
  invalid: boolean;
  invalidPressers: string[];
  readOnly: boolean;
  canAdd: boolean;
  onAdd: (button: HTMLButtonElement) => void;
  rows: {
    key: string;
    pressedBy: string;
    remove: () => void;
    action?: { presser: string; variable: boolean; label: string; edit: (button: HTMLButtonElement) => void };
  }[];
  dialog?: React.ReactNode;
}) {
  return <section aria-label="Keypad" className="space-y-3">
    <div className="flex items-center justify-between gap-3">
      <h3 className="text-sm font-semibold">Keypad</h3>
      {!readOnly && <Button size="sm" variant="secondary" disabled={!canAdd} onClick={event => onAdd(event.currentTarget)}>
        <Plus />Add
      </Button>}
    </div>
    {invalid && <IssueAnchor path={path} issues={issues}>Edit the keypad actions in {entry ? "flow JSON" : "Agent JSON"}.</IssueAnchor>}
    {invalidPressers.map(presser =>
      <IssueAnchor key={presser} path={[...path, presser]} issues={issues}>Edit this presser in {entry ? "flow JSON" : "Agent JSON"}.</IssueAnchor>)}
    {!rows.length && !invalid && <p className="rounded-md border border-dashed p-6 text-center text-sm text-muted-foreground">
      {entry ? "Add a key to transfer the caller after the opening." : human ? "Assign a key to let the caller or staff member transfer the call to an agent."
        : "Assign a key to let the caller transfer the call or set a boolean variable."}
    </p>}
    {rows.map(row => {
      const rowPath = [...path, row.pressedBy, row.key];
      const id = JSON.stringify(rowPath);
      const action = row.action;
      if (!action) return <IssueAnchor key={id} path={rowPath} issues={issues} className="rounded-md border p-3">
        <div className="flex items-center justify-between text-sm">Key {row.key}
          {!readOnly && <Button variant="ghost" size="icon-sm" aria-label={`Delete keypad action ${row.key}`} onClick={row.remove}><Trash2 /></Button>}
        </div>
      </IssueAnchor>;
      const { key } = row;
      const { presser, variable, label } = action;
      const Icon = variable ? Braces : PhoneForwarded;
      return <IssueAnchor key={id} path={rowPath} issues={issues} className="rounded-md border border-border/70 bg-card px-3 py-2">
        <div className="flex min-h-7 items-center justify-between gap-3">
          <div className="flex items-center gap-2"><span className="text-sm font-semibold">Key {key}</span><Badge variant="secondary">{presser}</Badge></div>
          {!readOnly && <div className="flex gap-1">
            <Button size="icon-sm" variant="ghost" aria-label={`Edit ${presser} key ${key}`} onClick={event => action.edit(event.currentTarget)}><Pencil /></Button>
            <Button size="icon-sm" variant="ghost" aria-label={`Delete ${presser} key ${key}`} onClick={row.remove}><Trash2 /></Button>
          </div>}
        </div>
        <p className="flex items-start gap-2 pb-1 text-sm"><Icon aria-label={variable ? "Variable" : "Transfer"} role="img" className="mt-0.5 size-4 shrink-0 text-muted-foreground" />
          <span className="min-w-0 wrap-anywhere">{label}</span>
        </p>
      </IssueAnchor>;
    })}
    {dialog}
  </section>;
}

function editableAction({ value, key, pressed_by }: ReturnType<typeof keypadRows>[number]): KeypadAction | undefined {
  if (!record(value) || !keypadKeys.includes(key as KeypadKey) || (pressed_by !== "caller" && pressed_by !== "self")) return;
  const position = { key: key as KeypadKey, pressed_by } as const;
  if (value.type === "transfer" && typeof value.participant === "string")
    return { ...position, type: "transfer", participant: value.participant };
  if (value.type === "variable" && typeof value.section === "string" && Array.isArray(value.path) && value.path.every(part => typeof part === "string"))
    return { ...position, type: "variable", section: value.section, path: value.path };
}
