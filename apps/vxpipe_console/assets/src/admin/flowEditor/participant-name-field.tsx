import { RenameField } from "./rename-field";
import { canonicalParticipantName, effectiveParticipantName } from "./participant-names";
import { setParticipantName } from "./participants";
import type { InspectorProps } from "./inspectorTypes";

/** Edit the display label in place. The source ref and pending JSON buffers stay attached. */
export function ParticipantNameField({ document, onChange, participantKey, label = "Agent name" }: InspectorProps & { participantKey: string; label?: string }) {
  const effective = effectiveParticipantName(document.flowDefinition, participantKey);
  return <RenameField key={participantKey} name={effective} label={label} placeholder={participantKey}
    path={["participants", participantKey, "name"]} disabled={document.readOnly} normalize={canonicalParticipantName}
    onRename={(name) => { onChange(setParticipantName(document, participantKey, name)); }} />;
}
