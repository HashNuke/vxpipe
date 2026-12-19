import type { ReactNode } from "react";
import { EntryKeypad } from "./entry-keypad";
import { EntryHandlerField } from "./entry-handler-field";
import { ConnectionPicker } from "./connection-picker";
import { ConnectionFields } from "./connection-fields";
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
  const { source, readOnly } = document;
  const key = source.incoming_call?.caller ?? source.outgoing_call?.callee ?? source.entry_caller;
  if (!key || !Object.hasOwn(source.participants, key)) return <CallConnectionPanelView />;
  const connection = lookups.renderConnection?.({ ...props, participantKey: key }) ??
      (lookups.asteriskAccounts && !document.source.outgoing_call ? <ConnectionPicker {...props} participantKey={key} services={lookups.telephonyServices} accounts={lookups.asteriskAccounts} loadNumbers={lookups.phoneNumbers} /> : <ConnectionFields {...props} participantKey={key} services={lookups.telephonyServices} loadNumbers={lookups.phoneNumbers} />);
  return <CallConnectionPanelView fields={{
    name: <ParticipantNameField label={source.outgoing_call ? "Callee name" : "Caller name"} document={document} onChange={onChange} issues={issues} participantKey={key} />,
    handler: <EntryHandlerField {...props} />,
    connection,
    ring: source.outgoing_call && {
      timeout: source.outgoing_call.ring_timeout_ms,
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
