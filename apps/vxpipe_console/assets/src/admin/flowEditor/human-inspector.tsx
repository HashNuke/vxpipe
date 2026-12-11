import { KeypadSection } from "./keypad-section";
import { ParticipantSource } from "./participant-source";
import { briefingVariables } from "./briefing-variables";
import { PromptEditor } from "./prompt-editor";
import { useIssueField } from "./issue-context";
import { useId, useState } from "react";
import { UserRound, Trash2 } from "lucide-react";
import { Button } from "../components/ui/button";
import { Dialog, DialogContent, DialogHeader, DialogTitle, DialogDescription, DialogFooter } from "../components/ui/dialog";
import type { CatalogCapability, ModelCatalog } from "../modelCatalog";
import { ConnectionFields } from "./connection-fields";
import { DurationField } from "./editor-fields";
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
  const [deleting, setDeleting] = useState(false);
  const { document, onChange, issues } = props;
  const target = participant(document.source, participantKey);
  if (target.type !== "human") return null;
  const entry = document.source.incoming_call?.caller ?? document.source.outgoing_call?.callee ?? document.source.entry_caller;
  const transferDestination = isTransferDestination(document.source, participantKey);
  const voiceKinds: CatalogCapability[] = transferDestination
    ? ["text_to_speech", "speech_to_text"]
    : ["speech_to_text"];
  return <aside className="flex h-full min-h-0 w-full flex-col overflow-hidden bg-background">
    <ParticipantSource {...props} catalog={catalog} participantKey={participantKey} heading={<><UserRound className="h-3.5 w-3.5" /><span>Human destination</span></>}
      actions={participantKey !== entry && <Button variant="outline" size="icon-sm" aria-label="Delete participant" disabled={document.readOnly} onClick={() => setDeleting(true)}><Trash2 className="h-4 w-4" /></Button>}>
    <HumanInspectorTabs document={document} issues={issues} focusRequest={props.focusRequest} nodeId={participantKey === entry ? "$entry" : participantKey} tab={tab} onTabChange={onTabChange} connection={<div className="space-y-5">
      <ParticipantNameField document={document} onChange={onChange} issues={issues} participantKey={participantKey} />
      <ConnectionFields {...props} participantKey={participantKey} services={lookups.telephonyServices} loadNumbers={lookups.phoneNumbers} />
      {transferDestination && <PrivateBriefingField {...props} participantKey={participantKey} value={target.transfer_notice ?? ""} />}
      <section className="space-y-3 rounded-md border border-border bg-muted/30 p-3" aria-label="Transfer timing">
        <DurationField label="Transfer attempt timeout (seconds)" path={["transfer_policy", "attempt_timeout_ms"]} issues={issues} disabled={document.readOnly} value={document.source.transfer_policy?.attempt_timeout_ms} hint="Applies to all transfers in this call. 1–120 seconds; leave blank for the runtime default."
          onChange={(value) => onChange(editSource(document, (source) => { source.transfer_policy ??= {}; if (value === undefined) delete source.transfer_policy.attempt_timeout_ms; else source.transfer_policy.attempt_timeout_ms = value; }))} />
      </section>
    </div>} data={<KeypadSection key={participantKey} {...props} participantKey={participantKey} />} voice={<ParticipantCapabilities {...props} participantKey={participantKey} catalog={catalog} kinds={voiceKinds} />} presence={<MediaPolicyFields {...props} participantKey={participantKey} />} />
    </ParticipantSource>
    <Dialog open={deleting} onOpenChange={setDeleting}><DialogContent><DialogHeader><DialogTitle>Delete {effectiveParticipantName(document.source, participantKey)}?</DialogTitle><DialogDescription>Remove this participant and its references from transfers, routes and overrides. If it handles incoming calls, choose a new handler before saving.</DialogDescription></DialogHeader><DialogFooter>
      <Button variant="outline" onClick={() => setDeleting(false)}>Cancel</Button><Button variant="destructive" disabled={document.readOnly} onClick={() => { onChange(removeParticipant(document, participantKey)); setDeleting(false); onRemoved?.(); }}>Delete participant</Button>
    </DialogFooter></DialogContent></Dialog>
  </aside>;
}

function PrivateBriefingField({ document, participantKey, issues, onChange, value }: InspectorProps & { participantKey: string; value: string }) {
  const helpId = useId();
  const fieldId = useId();
  const briefingPath = ["participants", participantKey, "transfer_notice"];
  const { ref, errors } = useIssueField(briefingPath, issues);
  const target = participant(document.source, participantKey);
  const isPhone = target.type === "human" && target.connection.mode === "dial" && target.connection.service !== "web";
  return <div ref={ref} data-field-path={JSON.stringify(briefingPath)} tabIndex={-1} className="space-y-2">
    <PromptEditor key={participantKey} id={fieldId} liquidBriefing value={value} readOnly={document.readOnly}
      invalid={errors.length > 0} describedBy={helpId} mentions={[]} transferOptions={[]} variableOptions={briefingVariables(document.source.call_variables)}
      onCommit={notice => onChange(editSource(document, source => {
        const human = participant(source, participantKey);
        if (human.type !== "human") return;
        if (notice) human.transfer_notice = notice;
        else delete human.transfer_notice;
      }))} />
    <div id={helpId} className="space-y-1 text-xs">
      <p className="text-muted-foreground">Unset variables render empty. Use <code>{'{{ section.name | default: "unknown" }}'}</code> for a fallback.</p>
      {isPhone && <p className="text-muted-foreground">Automatically added at the end: “Please press 1 to connect the call”.</p>}
      {errors.map(issue => <p key={issue.reason} className="text-destructive">{issue.reason}</p>)}
    </div>
  </div>;
}
