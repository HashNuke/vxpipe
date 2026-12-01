import { useContext } from "react";
import { CredentialNamesContext } from "./credential-names";
import type { ModelCatalog } from "../modelCatalog";
import { agentModelKinds, agentModelMode, setAgentModelMode } from "./agent-models";
import { DecisionsAgentField } from "./decisions-field";
import { ModelTypeField } from "./model-type-field";
import type { InspectorProps } from "./inspectorTypes";
import { ParticipantCapabilities } from "./participant-capabilities";

export function AgentModelsPanel(props: InspectorProps & { participantKey: string; catalog: ModelCatalog }) {
  const { document, participantKey, catalog, onChange, issues } = props;
  const credentialNames = useContext(CredentialNamesContext);
  const mode = agentModelMode(document.source, participantKey);
  return <div className="space-y-5">
    <ModelTypeField path={["participants", participantKey, "capabilities"]} issues={issues} disabled={document.readOnly} value={mode}
      catalog={catalog} configured={kind => !!(document.source.participants[participantKey]?.capabilities?.[kind] || document.source.defaults?.capabilities?.[kind])}
      hint={mode === "speech_to_speech" ? "One model handles speech input and speech output." : "Choose an LLM for responses and Text-to-Speech for this agent's voice."}
      onSelect={(next, loaded) => onChange(setAgentModelMode(document, participantKey, next, loaded, credentialNames))} />
    <ParticipantCapabilities {...props} kinds={agentModelKinds[mode]} required />
    <DecisionsAgentField {...props} participantKey={participantKey} />
  </div>;
}
