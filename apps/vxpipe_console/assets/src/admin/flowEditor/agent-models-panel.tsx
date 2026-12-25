import type { CatalogCapability, ModelCatalog } from "../modelCatalog";
import { type AgentModelMode, agentModelKinds, agentModelMode, selectedAgentModelMode, setAgentModelMode } from "./agent-models";
import { agent } from "./edits";
import { DecisionsAgentField } from "./decisions-field";
import { ModelTypeField } from "./model-type-field";
import type { InspectorProps } from "./inspectorTypes";
import { ParticipantCapabilities } from "./participant-capabilities";

export function AgentModelsPanel(props: InspectorProps & { participantKey: string; catalog: ModelCatalog }) {
  const { document, participantKey, onChange, issues } = props;
  const selected = selectedAgentModelMode(agent(document.flowDefinition, participantKey));
  const effective = agentModelMode(document.flowDefinition, participantKey);
  const stored = agent(document.flowDefinition, participantKey).capabilities ?? {};
  const inactiveKinds = (effective === "llm" ? agentModelKinds.speech_to_speech : agentModelKinds.llm)
    .filter((kind) => Object.hasOwn(stored, kind));
  return <AgentModelsPanelView {...{ participantKey, issues, selected }} readOnly={document.readOnly}
    onMode={mode => onChange(setAgentModelMode(document, participantKey, mode))}
    active={<ParticipantCapabilities key={effective} {...props} kinds={agentModelKinds[effective]} required />}
    inactive={inactiveKinds.map(kind => ({ kind, field: <ParticipantCapabilities {...props} kinds={[kind]} required={false} /> }))}
    decisions={<DecisionsAgentField {...props} participantKey={participantKey} />} />;
}

export function AgentModelsPanelView({ participantKey, issues, selected, readOnly, onMode, active, inactive, decisions }: {
  participantKey: string;
  issues?: InspectorProps["issues"];
  selected: AgentModelMode | "inherit";
  readOnly: boolean;
  onMode: (mode: AgentModelMode | "inherit") => void;
  active: React.ReactNode;
  inactive: { kind: CatalogCapability; field: React.ReactNode }[];
  decisions: React.ReactNode;
}) {
  return <div className="space-y-5">
    <ModelTypeField path={["participants", participantKey, "model_type"]} issues={issues} disabled={readOnly} value={selected}
      onInherit={() => onMode("inherit")}
      hint={selected === "inherit" ? "Inherits the call response path. Stored selections are kept and remain editable." : selected === "speech_to_speech" ? "One model handles speech input and speech output." : "Choose an LLM for responses and Text-to-Speech for this agent's voice."}
      onSelect={onMode} />
    {active}
    {inactive.length > 0 && <div className="space-y-3">
      <p className="text-xs text-muted-foreground">Inactive selections are kept for round-trip and stay editable. They are not used until this agent switches to their path.</p>
      {inactive.map(({ kind, field }) => <div key={kind} className="space-y-1">
        <p className="text-xs text-muted-foreground">Inactive</p>
        {field}
      </div>)}
    </div>}
    {decisions}
  </div>;
}
