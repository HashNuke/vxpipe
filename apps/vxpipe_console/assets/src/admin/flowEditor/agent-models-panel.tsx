import type { ModelCatalog } from "../modelCatalog";
import { agentModelKinds, agentModelMode, selectedAgentModelMode, setAgentModelMode } from "./agent-models";
import { agent } from "./edits";
import { DecisionsAgentField } from "./decisions-field";
import { ModelTypeField } from "./model-type-field";
import type { InspectorProps } from "./inspectorTypes";
import { ParticipantCapabilities } from "./participant-capabilities";

export function AgentModelsPanel(props: InspectorProps & { participantKey: string; catalog: ModelCatalog }) {
  const { document, participantKey, onChange, issues } = props;
  const selected = selectedAgentModelMode(agent(document.source, participantKey));
  const effective = agentModelMode(document.source, participantKey);
  const stored = agent(document.source, participantKey).capabilities ?? {};
  const inactiveKinds = (effective === "llm" ? agentModelKinds.speech_to_speech : agentModelKinds.llm)
    .filter((kind) => Object.hasOwn(stored, kind));
  return <div className="space-y-5">
    <ModelTypeField path={["participants", participantKey, "model_type"]} issues={issues} disabled={document.readOnly} value={selected}
      onInherit={() => onChange(setAgentModelMode(document, participantKey, "inherit"))}
      hint={selected === "inherit" ? "Inherits the call response path. Stored selections are kept and remain editable." : selected === "speech_to_speech" ? "One model handles speech input and speech output." : "Choose an LLM for responses and Text-to-Speech for this agent's voice."}
      onSelect={(next) => onChange(setAgentModelMode(document, participantKey, next))} />
    <ParticipantCapabilities key={effective} {...props} kinds={agentModelKinds[effective]} required />
    {inactiveKinds.length > 0 && <div className="space-y-3">
      <p className="text-xs text-muted-foreground">Inactive selections are kept for round-trip and stay editable. They are not used until this agent switches to their path.</p>
      {inactiveKinds.map((kind) => <div key={kind} className="space-y-1">
        <p className="text-xs text-muted-foreground">Inactive</p>
        <ParticipantCapabilities {...props} kinds={[kind]} required={false} />
      </div>)}
    </div>}
    <DecisionsAgentField {...props} participantKey={participantKey} />
  </div>;
}
