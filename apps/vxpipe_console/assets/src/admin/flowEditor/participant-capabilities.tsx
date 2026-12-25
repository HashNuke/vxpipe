import type { CatalogCapability, ModelCatalog } from "../modelCatalog";
import { CapabilityFields } from "./capability-fields";
import { participant, setCapability } from "./edits";
import type { InspectorProps } from "./inspectorTypes";

const labels: Record<CatalogCapability, string> = { speech_to_text: "Speech to text", text_to_speech: "Text to speech", speech_to_speech: "Speech to speech", model_inference: "Language model", decisions: "Decisions" };
export function ParticipantCapabilities({ document, onChange, issues, participantKey, catalog, kinds = ["speech_to_text"], required = false, disabled = false }: InspectorProps & { participantKey: string; catalog: ModelCatalog; kinds?: CatalogCapability[]; required?: boolean; disabled?: boolean }) {
  const target = participant(document.flowDefinition, participantKey);
  const fields = kinds.map(kind => {
    const inherited = document.flowDefinition.defaults?.capabilities?.[kind];
    const field = (
      <CapabilityFields conversationLanguages={document.flowDefinition.conversation_languages} kind={kind} path={["participants", participantKey, "capabilities", kind]} value={target.capabilities?.[kind] ?? inherited} catalog={catalog} issues={issues} disabled={document.readOnly || disabled}
        inherited={inherited} defaultLabel={required && !inherited ? "Choose provider" : "Not configured"} defaultDisabled={required && !inherited}
        onChange={(selection) => onChange(setCapability(document, participantKey, kind, selection))} />
    );
    return { kind, field };
  });
  return <ParticipantCapabilitiesView human={target.type === "human"} fields={fields} />;
}

export function ParticipantCapabilitiesView({ human, fields }: {
  human: boolean;
  fields: { kind: CatalogCapability; field: React.ReactNode }[];
}) {
  return <div className="space-y-6">{fields.map(({ kind, field }) => {
    return <section key={kind} aria-label={labels[kind]} className="space-y-3 border-t pt-4">
      <h3 className="text-sm font-semibold">{labels[kind]}</h3>
      {kind === "speech_to_text" && <p className="text-xs text-muted-foreground">Inherit uses the call recognizer. Choose a provider to override it for this person. Media settings control transcript storage and delivery.</p>}
      {kind === "text_to_speech" && human && <p className="text-xs text-muted-foreground">Inherit uses the call Text-to-Speech voice for the private briefing. Choose a provider to override it for this person.</p>}
      {field}
    </section>;
  })}</div>;
}
