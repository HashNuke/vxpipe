import { KeypadSection } from "./keypad-section";
import { ParticipantSource } from "./participant-source";
import { briefingVariables } from "./briefing-variables";
import { PromptEditor } from "./prompt-editor";
import { useIssueField } from "./issue-context";
import { useId } from "react";
import { ParticipantInspectorView } from "./participant-inspector-view";
import type { CatalogCapability, ModelCatalog } from "../modelCatalog";
import { ConnectionPicker } from "./connection-picker";
import { ConnectionFields } from "./connection-fields";
import { editSource } from "./editSource";
import { participant } from "./edits";
import { HumanInspectorTabs, type HumanInspectorTab } from "./human-inspector-tabs";
import type { EditorLookups, InspectorProps } from "./inspectorTypes";
import { MediaPolicyFields } from "./media-policy-fields";
import { ParticipantCapabilities } from "./participant-capabilities";
import { removeParticipant } from "./participants";
import { isTransferDestination } from "./transfer-destination";
import { ParticipantNameField } from "./participant-name-field";
import { effectiveParticipantName } from "./participant-names";

export function HumanInspector({ catalog, lookups, participantKey, onRemoved, tab, onTabChange, ...props }: InspectorProps & { catalog: ModelCatalog; lookups: EditorLookups; participantKey: string; onRenamed?: (key: string) => void; onRemoved?: () => void; tab?: HumanInspectorTab; onTabChange?: (tab: HumanInspectorTab) => void }) {
  const { document, onChange, issues } = props;
  const target = participant(document.source, participantKey);
  if (target.type !== "human") return null;
  const entry = document.source.incoming_call?.caller ?? document.source.outgoing_call?.callee ?? document.source.entry_caller;
  const transferDestination = isTransferDestination(document.source, participantKey);
  const voiceKinds: CatalogCapability[] = transferDestination
    ? ["text_to_speech", "speech_to_text"]
    : ["speech_to_text"];
  return <ParticipantInspectorView kind="human" name={effectiveParticipantName(document.source, participantKey)}
    readOnly={document.readOnly} onDelete={participantKey === entry ? undefined : () => {
      onChange(removeParticipant(document, participantKey));
      onRemoved?.();
    }}
    renderSource={frame => <ParticipantSource {...props} catalog={catalog} participantKey={participantKey} {...frame} />}>
    <HumanInspectorTabs document={document} issues={issues} focusRequest={props.focusRequest} nodeId={participantKey === entry ? "$entry" : participantKey} tab={tab} onTabChange={onTabChange} connection={<div className="space-y-5">
      <ParticipantNameField document={document} onChange={onChange} issues={issues} participantKey={participantKey} />
      {lookups.renderConnection?.({ ...props, participantKey }) ??
        (lookups.asteriskAccounts && !document.source.outgoing_call ? <ConnectionPicker {...props} participantKey={participantKey} services={lookups.telephonyServices} accounts={lookups.asteriskAccounts} loadNumbers={lookups.phoneNumbers} /> : <ConnectionFields {...props} participantKey={participantKey} services={lookups.telephonyServices} loadNumbers={lookups.phoneNumbers} />)}
      {transferDestination && <PrivateBriefingField {...props} participantKey={participantKey} value={target.transfer_notice ?? ""} />}
    </div>} data={<KeypadSection key={participantKey} {...props} participantKey={participantKey} />} voice={<ParticipantCapabilities {...props} participantKey={participantKey} catalog={catalog} kinds={voiceKinds} />} presence={<MediaPolicyFields {...props} participantKey={participantKey} />} />
  </ParticipantInspectorView>;
}

function PrivateBriefingField({ document, participantKey, issues, onChange, value }: InspectorProps & { participantKey: string; value: string }) {
  const target = participant(document.source, participantKey);
  const isPhone = target.type === "human" && target.connection.mode === "dial" && target.connection.service !== "web";
  return <PrivateBriefingView {...{ participantKey, issues, isPhone, value }} readOnly={document.readOnly}
    variables={briefingVariables(document.source.call_variables)}
    onCommit={notice => onChange(editSource(document, source => {
        const human = participant(source, participantKey);
        if (human.type !== "human") return;
        if (notice) human.transfer_notice = notice;
        else delete human.transfer_notice;
      }))} />;
}

export function PrivateBriefingView({ participantKey, issues, isPhone, value, readOnly, variables, onCommit }: {
  participantKey: string;
  issues?: InspectorProps["issues"];
  isPhone: boolean;
  value: string;
  readOnly: boolean;
  variables: ReturnType<typeof briefingVariables>;
  onCommit: (notice: string) => void;
}) {
  const helpId = useId();
  const fieldId = useId();
  const briefingPath = ["participants", participantKey, "transfer_notice"];
  const { ref, errors } = useIssueField(briefingPath, issues);
  return <div ref={ref} data-field-path={JSON.stringify(briefingPath)} tabIndex={-1} className="space-y-2">
    <PromptEditor key={participantKey} id={fieldId} liquidBriefing value={value} readOnly={readOnly}
      invalid={errors.length > 0} describedBy={helpId} mentions={[]} transferOptions={[]} variableOptions={variables}
      onCommit={onCommit} />
    <div id={helpId} className="space-y-1 text-xs">
      <p className="text-muted-foreground">Unset variables render empty. Use <code>{'{{ section.name | default: "unknown" }}'}</code> for a fallback.</p>
      {isPhone && <p className="text-muted-foreground">Automatically added at the end: “Please press 1 to connect the call”.</p>}
      {errors.map(issue => <p key={issue.reason} className="text-destructive">{issue.reason}</p>)}
    </div>
  </div>;
}
