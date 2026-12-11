import { ChoiceField, DurationField } from "./editor-fields";
import { editSource } from "./editSource";
import { KeypadSection } from "./keypad-section";
import { keypadRows } from "./keypad-actions";
import { effectiveParticipantName } from "./participant-names";
import type { InspectorProps } from "./inspectorTypes";

export function EntryKeypad({ document, onChange, issues }: InspectorProps) {
  const { source, readOnly } = document;
  const entry = source.participants.__entry__;
  const handler = (source.incoming_call ?? source.outgoing_call)?.handled_by;
  const path = ["participants", "__entry__"];
  return <div className="space-y-3 border-t pt-4">
    <KeypadSection {...{ document, onChange, issues }} participantKey="__entry__" />
    <p className="text-xs text-muted-foreground">Keys pressed while the opening plays are ignored. Browser callers have no keypad and get the no-key outcome.</p>
    {entry && keypadRows(entry.keypad_actions).length > 0 && <>
      <DurationField label="Wait for a key (seconds)" min={1} max={30} hint="1–30 seconds." path={[...path, "wait_for_key_ms"]}
        issues={issues} disabled={readOnly} value={entry.wait_for_key_ms ?? 7000}
        onChange={value => onChange(editSource(document, draft => {
          if (value === undefined) delete draft.participants.__entry__!.wait_for_key_ms;
          else draft.participants.__entry__!.wait_for_key_ms = value;
        }))} />
      <ChoiceField label="If no key is pressed" path={[...path, "on_no_key"]} issues={issues} disabled={readOnly}
        value={entry.on_no_key ?? "hangup"} choices={[{ value: "hangup", label: "Hang up" },
          { value: "handoff", label: `Hand off to ${handler ? effectiveParticipantName(source, handler) : "the handler"}` }]}
        onChange={value => onChange(editSource(document, draft => {
          if (value === "handoff") draft.participants.__entry__!.on_no_key = value;
          else delete draft.participants.__entry__!.on_no_key;
        }))} />
    </>}
  </div>;
}
