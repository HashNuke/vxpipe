import { ChoiceField, DurationField } from "./editor-fields";
import { editSource } from "./editSource";
import type { InspectorProps } from "./inspectorTypes";
import type { Visibility } from "./types";
const levels = [{ value: "hidden", label: "Hidden" }, { value: "metadata", label: "Metadata" }, { value: "full", label: "Full" }];
export function AdvancedPanel({ document, onChange, issues }: InspectorProps) {
  const { flowDefinition, readOnly } = document;
  const caller = flowDefinition.incoming_call && flowDefinition.participants[flowDefinition.incoming_call.caller];
  return <AdvancedPanelView
    unsupportedRecovery={Boolean(flowDefinition.transfer_policy?.recovery_destination && caller?.type === "human" && caller.connection?.connection_type === "sip")} schema={flowDefinition.schema_version} readOnly={readOnly} issues={issues}
    visibility={flowDefinition.tool_visibility ?? "hidden"} duration={flowDefinition.limits?.max_duration_ms}
    timeout={flowDefinition.transfer_policy?.attempt_timeout_ms}
    onVisibility={value => onChange(editSource(document, next => {
      if (value === "hidden") delete next.tool_visibility;
      else next.tool_visibility = value as Visibility;
    }))}
    onDuration={value => onChange(editSource(document, next => {
      next.limits ??= {};
      if (value === undefined) delete next.limits.max_duration_ms;
      else next.limits.max_duration_ms = value;
    }))}
    onTimeout={value => onChange(editSource(document, next => {
      next.transfer_policy ??= {};
      if (value === undefined) delete next.transfer_policy.attempt_timeout_ms;
      else next.transfer_policy.attempt_timeout_ms = value;
    }))}
  />;
}

export function AdvancedPanelView({
  unsupportedRecovery, schema, readOnly, issues, visibility, duration, timeout, onVisibility, onDuration, onTimeout,
}: Pick<InspectorProps, "issues"> & {
  unsupportedRecovery?: boolean;
  schema: string;
  readOnly: boolean;
  visibility: Visibility;
  duration?: number;
  timeout?: number;
  onVisibility: (value: string) => void;
  onDuration: (milliseconds?: number) => void;
  onTimeout: (milliseconds?: number) => void;
}) {
  return <fieldset disabled={readOnly} className="space-y-5">
    <p className="text-xs text-muted-foreground">Schema {schema}</p>
    <ChoiceField layout="responsive-inline" labelClassName="sm:w-60" label="Default tool visibility" path={["tool_visibility"]} issues={issues} disabled={readOnly} value={visibility} choices={levels}
      onChange={onVisibility} />
    <DurationField layout="responsive-inline" labelClassName="sm:w-60" label="Max call duration (seconds)" path={["limits", "max_duration_ms"]} issues={issues} disabled={readOnly} hint="Leave blank to use the runtime default." value={duration}
      onChange={onDuration} />
    <DurationField layout="responsive-inline" labelClassName="sm:w-60" label="Transfer attempt timeout (seconds)" path={["transfer_policy", "attempt_timeout_ms"]} issues={issues} disabled={readOnly} hint="1–120 seconds. Leave blank to use the runtime default." value={timeout}
      onChange={onTimeout} />
    {unsupportedRecovery && <p role="status" className="rounded-md border p-3 text-sm">
      This SIP connection cannot transfer the caller if speech recognition fails. Ordinary transfers still work.
    </p>}
  </fieldset>;
}
