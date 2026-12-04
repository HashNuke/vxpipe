import { useContext } from "react";
import { CredentialNamesContext } from "./credential-names";
import type { ModelCatalog } from "../modelCatalog";
import { agentModelKinds, agentModelMode, selectedAgentModelMode, setAgentModelMode } from "./agent-models";
import { agent } from "./edits";
import { DecisionsAgentField } from "./decisions-field";
import { ModelTypeField } from "./model-type-field";
import type { InspectorProps } from "./inspectorTypes";
import { ParticipantCapabilities } from "./participant-capabilities";

export function AgentModelsPanel(props: InspectorProps & { participantKey: string; catalog: ModelCatalog }) {
  const { document, participantKey, catalog, onChange, issues } = props;
  const credentialNames = useContext(CredentialNamesContext);
  const mode = selectedAgentModelMode(agent(document.source, participantKey));
  return <div className="space-y-5">
    <ModelTypeField path={["participants", participantKey, "model_type"]} issues={issues} disabled={document.readOnly} value={mode}
      catalog={catalog} configured={kind => !!(document.source.participants[participantKey]?.capabilities?.[kind] || document.source.defaults?.capabilities?.[kind])}
      onInherit={() => onChange(setAgentModelMode(document, participantKey, "inherit", catalog))}
      hint={mode === "inherit" ? "To change the model or voice for this agent, select a model type." : mode === "speech_to_speech" ? "One model handles speech input and speech output." : "Choose an LLM for responses and Text-to-Speech for this agent's voice."}
      onSelect={(next, loaded) => onChange(setAgentModelMode(document, participantKey, next, loaded, credentialNames))} />
    <ParticipantCapabilities key={mode} {...props} disabled={mode === "inherit"} kinds={agentModelKinds[agentModelMode(document.source, participantKey)]} required />
    <DecisionsAgentField {...props} participantKey={participantKey} />
  </div>;
}
