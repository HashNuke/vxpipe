import { ChoiceField } from "./editor-fields";
import { editSource } from "./editSource";
import { effectiveParticipantName } from "./participant-names";
import type { InspectorProps } from "./inspectorTypes";

export function EntryHandlerField({ document, onChange, issues = [] }: InspectorProps) {
  const { source, readOnly } = document;
  const outgoing = Boolean(source.outgoing_call);
  const direction = outgoing ? "outgoing_call" : "incoming_call";
  const block = source.outgoing_call ?? source.incoming_call;
  const handler = block?.handled_by ?? source.entry_receiver ?? "";
  const entry = source.outgoing_call?.callee ?? source.incoming_call?.caller ?? source.entry_caller ?? "";
  const choices = Object.entries(source.participants)
    .filter(([key, participant]) => key !== "__entry__" && key !== entry &&
      (participant.type === "agent" || (!outgoing && participant.type === "human")))
    .map(([value, participant]) => {
      const label = effectiveParticipantName(source, value);
      const disabled = participant.type === "human" &&
        (participant.connection?.mode !== "receive" || participant.connection.admission !== "start_call");
      return { value, disabled, label: disabled ? `${label} (Transfers only)` : label };
    });
  const selected = choices.find(choice => choice.value === handler);
  if (!selected) choices.push({ value: handler, label: "Choose a handler", disabled: true });
  function changeHandler(value: string) {
    onChange(editSource(document, (next) => {
      if (next.outgoing_call) next.outgoing_call.handled_by = value;
      else if (next.incoming_call) next.incoming_call.handled_by = value;
    }));
  }
  const repair = !selected ? "Choose who will answer this call." : selected.disabled
    ? "This person can only receive transfers. Choose another handler." : undefined;
  const path = [direction, "handled_by"];
  const fieldIssues = repair && !issues.some(issue => issue.reason === repair && issue.path[0] === direction && issue.path[1] === "handled_by")
    ? [{ code: "invalid_flow", path, reason: repair }, ...issues] : issues;
  return <ChoiceField label="Handled by" path={path} issues={fieldIssues} value={handler}
    choices={choices} onChange={changeHandler} disabled={readOnly}
    hint={repair ? undefined : outgoing ? "Outgoing calls must be handled by an agent." : "Choose the agent or human who handles the caller."} />;
}
