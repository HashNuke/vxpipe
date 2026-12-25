import type { ReactNode } from "react";
import { EntryKeypad } from "./entry-keypad";
import { EntryHandlerField } from "./entry-handler-field";
import { ParticipantConnection } from "./connection-picker";
import { DurationField } from "./editor-fields";
import { editSource } from "./editSource";
import { ParticipantNameField } from "./participant-name-field";
import type { EditorLookups, InspectorProps } from "./inspectorTypes";
import type { ModelCatalog } from "../modelCatalog";
import { EntryOpening } from "./entry-opening";

export function CallConnectionPanel({ lookups, catalog, ...props }: InspectorProps & {
  lookups: Pick<EditorLookups, "telephonyServices" | "phoneNumbers" | "renderConnection" | "asteriskAccounts">;
  catalog: ModelCatalog;
}) {
  const { document, onChange, issues } = props;
  const { flowDefinition, readOnly } = document;
  const key = flowDefinition.incoming_call?.caller ?? flowDefinition.outgoing_call?.callee ?? flowDefinition.entry_caller;
  if (!key || !Object.hasOwn(flowDefinition.participants, key)) return <CallConnectionPanelView />;
  return <CallConnectionPanelView fields={{
    name: <ParticipantNameField label={flowDefinition.outgoing_call ? "Callee name" : "Caller name"} document={document} onChange={onChange} issues={issues} participantKey={key} />,
    handler: <EntryHandlerField {...props} />,
    connection: <ParticipantConnection {...props} participantKey={key} lookups={lookups} />,
    ring: flowDefinition.outgoing_call && {
      timeout: flowDefinition.outgoing_call.ring_timeout_ms,
      disabled: readOnly,
      issues,
      onChange: value => onChange(editSource(document, draft => {
        if (!draft.outgoing_call) return;
        if (value === undefined) delete draft.outgoing_call.ring_timeout_ms;
        else draft.outgoing_call.ring_timeout_ms = value;
      })),
    },
    opening: <EntryOpening {...props} catalog={catalog} />,
    keypad: <EntryKeypad {...props} />,
  }} />;
}

export function CallConnectionPanelView({ fields }: { fields?: {
  name: ReactNode;
  handler: ReactNode;
  connection: ReactNode;
  ring?: { timeout?: number; disabled: boolean; issues?: InspectorProps["issues"]; onChange: (value?: number) => void };
  opening: ReactNode;
  keypad: ReactNode;
} }) {
  if (!fields) return <p className="text-sm">The call entry is missing. Restore it in the flow JSON.</p>;
  const { name, handler, connection, ring, opening, keypad } = fields;
  return <div className="space-y-5 text-sm">
    {name}
    {handler}
    {connection}
    {ring && <DurationField label="Ring timeout (seconds)" path={["outgoing_call", "ring_timeout_ms"]}
      issues={ring.issues} disabled={ring.disabled} value={ring.timeout}
      hint="5–60 seconds. Leave blank for the 30-second default." onChange={ring.onChange} />}
    {opening}
    {keypad}
  </div>;
}
