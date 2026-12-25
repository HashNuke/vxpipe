import { capabilityProviderName } from "../setupCatalog";
import type { ModelCatalog } from "../modelCatalog";
import { CapabilityFields } from "./capability-fields";
import { ChoiceField } from "./editor-fields";
import { setCapability } from "./edits";
import type { InspectorProps } from "./inspectorTypes";

export function DecisionsCallField({ document, onChange, catalog, issues }: InspectorProps & { catalog: ModelCatalog }) {
  const value = document.flowDefinition.defaults?.capabilities?.decisions;
  return <CapabilityFields kind="decisions" path={["defaults", "capabilities", "decisions"]} value={value}
      onChange={(selection) => onChange(setCapability(document, null, "decisions", selection))} catalog={catalog}
      issues={issues} disabled={document.readOnly} defaultLabel="Choose provider" />;
}

export function DecisionsAgentField({ document, issues, participantKey }: InspectorProps & { participantKey: string }) {
  const effective = document.flowDefinition.defaults?.capabilities?.decisions;
  return <ChoiceField label="Decisions" path={["participants", participantKey, "capabilities", "decisions"]}
    issues={issues} disabled value={effective?.model ?? ""}
    choices={effective ? [{ value: effective.model, label: `${capabilityProviderName(effective.provider)} · ${effective.model}` }] : [{ value: "", label: "Not configured", disabled: true }]}
    hint="Change the Decisions model in Call settings → Models."
    onChange={() => {}} />;
}
