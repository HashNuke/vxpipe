import type { ReactNode } from "react";
import { ChoiceField, DurationField } from "./editor-fields";
import { editSource } from "./editSource";
import { KeypadSection } from "./keypad-section";
import { keypadRows } from "./keypad-actions";
import { effectiveParticipantName } from "./participant-names";
import type { InspectorProps } from "./inspectorTypes";

export function EntryKeypad({ document, onChange, issues }: InspectorProps) {
  const { flowDefinition, readOnly } = document;
  const entry = flowDefinition.participants.__entry__;
  const handler = (flowDefinition.incoming_call ?? flowDefinition.outgoing_call)?.handled_by;
  return <EntryKeypadView readOnly={readOnly} issues={issues}
    keypad={<KeypadSection {...{ document, onChange, issues }} participantKey="__entry__" />}
    timing={entry && keypadRows(entry.keypad_actions).length > 0 ? {
      waitMs: entry.wait_for_key_ms ?? 7000,
      noKey: entry.on_no_key ?? "hangup",
      handler: handler ? effectiveParticipantName(flowDefinition, handler) : "the handler",
      onWait: value => onChange(editSource(document, draft => {
          if (value === undefined) delete draft.participants.__entry__!.wait_for_key_ms;
          else draft.participants.__entry__!.wait_for_key_ms = value;
        })),
      onNoKey: value => onChange(editSource(document, draft => {
          if (value === "handoff") draft.participants.__entry__!.on_no_key = value;
          else delete draft.participants.__entry__!.on_no_key;
        })),
    } : undefined} />;
}

export function EntryKeypadView({ keypad, timing, readOnly, issues }: {
  keypad: ReactNode;
  timing?: {
    waitMs: number;
    noKey: string;
    handler: string;
    onWait: (value?: number) => void;
    onNoKey: (value: string) => void;
  };
  readOnly: boolean;
  issues?: InspectorProps["issues"];
}) {
  const path = ["participants", "__entry__"];
  return <div className="space-y-3 border-t pt-4">
    {keypad}
    <p className="text-xs text-muted-foreground">Keys pressed while the opening plays are ignored. Browser callers have no keypad and get the no-key outcome.</p>
    {timing && <>
      <DurationField label="Wait for a key (seconds)" min={1} max={30} hint="1–30 seconds." path={[...path, "wait_for_key_ms"]}
        issues={issues} disabled={readOnly} value={timing.waitMs}
        onChange={timing.onWait} />
      <ChoiceField label="If no key is pressed" path={[...path, "on_no_key"]} issues={issues} disabled={readOnly}
        value={timing.noKey} choices={[{ value: "hangup", label: "Hang up" },
          { value: "handoff", label: `Hand off to ${timing.handler}` }]}
        onChange={timing.onNoKey} />
    </>}
  </div>;
}
