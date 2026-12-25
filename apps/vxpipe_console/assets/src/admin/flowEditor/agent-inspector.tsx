import { KeypadSection } from "./keypad-section";
import { ParticipantSource } from "./participant-source";
import { useLayoutEffect, useRef, useState } from "react";
import { ParticipantInspectorView } from "./participant-inspector-view";
import { Tabs, TabsContent, TabsList, TabsTrigger } from "../components/ui/tabs";
import type { ModelCatalog } from "../modelCatalog";
import { IssueCount } from "./issue-count";
import { issueCounts } from "./issues";
import { InspectorIssues, UnplacedIssues } from "./issue-scope";
import { AgentPromptPanel } from "./agent-prompt-panel";
import { AgentModelsPanel } from "./agent-models-panel";
import { AgentToolsPanel } from "./agent-tools-panel";
import { AgentTransfersPanel } from "./agent-transfers-panel";
import { GuardrailsPanel } from "./guardrails-panel";
import type { EditorLookups, InspectorProps } from "./inspectorTypes";
import { MediaPolicyFields } from "./media-policy-fields";
import { removeParticipant } from "./participants";
import { ParticipantNameField } from "./participant-name-field";
import { effectiveParticipantName } from "./participant-names";
import { SectionPermissionMatrix } from "./section-permission-matrix";

const standardTabs = [
  { id: "prompt", label: "Prompt" }, { id: "voice", label: "Models" },
  { id: "variables", label: "Data" }, { id: "transfers", label: "Transfers" },
  { id: "tools", label: "Tools" }, { id: "presence", label: "Media" },
  { id: "guardrails", label: "Guardrails" },
] as const;
export type AgentInspectorTab = typeof standardTabs[number]["id"];
export function AgentInspector({ catalog, lookups, participantKey, onRemoved, tab: requestedTab, onTabChange, ...props }: InspectorProps & { catalog: ModelCatalog; lookups: EditorLookups; participantKey: string; onRenamed?: (key: string) => void; onRemoved?: () => void; tab?: AgentInspectorTab; onTabChange?: (tab: AgentInspectorTab) => void }) {
  const tab = requestedTab;
  const [active, setActive] = useState<AgentInspectorTab>("prompt");
  const { document, onChange } = props;
  const counts = issueCounts(document.flowDefinition, props.issues ?? []).tabs[participantKey] ?? {};
  return <InspectorIssues flowDefinition={document.flowDefinition} issues={props.issues} request={props.focusRequest} nodeId={participantKey} tab={tab ?? active}>
    <ParticipantInspectorView kind="agent" name={effectiveParticipantName(document.flowDefinition, participantKey)}
      readOnly={document.readOnly} onDelete={() => {
        onChange(removeParticipant(document, participantKey));
        onRemoved?.();
      }}
      renderSource={frame => <ParticipantSource {...props} catalog={catalog} participantKey={participantKey} {...frame} />}>
      <AgentInspectorView active={tab ?? active} counts={counts}
        onTabChange={next => { setActive(next); onTabChange?.(next); }}
        nameField={<ParticipantNameField document={document} onChange={onChange} issues={props.issues} participantKey={participantKey} />}
        panels={{
          guardrails: <GuardrailsPanel {...props} participantKey={participantKey} />,
          prompt: <AgentPromptPanel {...props} participantKey={participantKey} catalog={lookups.toolCatalog} />,
          voice: <AgentModelsPanel {...props} participantKey={participantKey} catalog={catalog} />,
          variables: <div key={participantKey} className="space-y-6">
            <SectionPermissionMatrix {...props} agentKey={participantKey} />
            <KeypadSection {...props} participantKey={participantKey} />
          </div>,
          transfers: <AgentTransfersPanel {...props} participantKey={participantKey} />,
          tools: <AgentToolsPanel key={participantKey} {...props} participantKey={participantKey} integrations={lookups.mcpIntegrations} catalog={lookups.toolCatalog} />,
          presence: <MediaPolicyFields {...props} participantKey={participantKey} />,
        }} />
    </ParticipantInspectorView>
  </InspectorIssues>;
}

export function AgentInspectorView({ active, counts, onTabChange, nameField, panels }: {
  active: AgentInspectorTab;
  counts: Partial<Record<AgentInspectorTab, number>>;
  onTabChange: (tab: AgentInspectorTab) => void;
  nameField: React.ReactNode;
  panels: Record<AgentInspectorTab, React.ReactNode>;
}) {
  const tabBar = useRef<HTMLDivElement>(null);
  useLayoutEffect(() => { tabBar.current?.querySelector<HTMLElement>('[role="tab"][data-state="active"]')?.scrollIntoView({ block: "nearest", inline: "nearest" }); }, [active]);
  return <>
    <div className="shrink-0 px-4 pb-2">{nameField}</div>
    <Tabs value={active} onValueChange={value => onTabChange(value as AgentInspectorTab)} className="min-h-0 flex-1 gap-0">
      <div ref={tabBar} className="shrink-0 overflow-x-auto border-b px-4 py-3"><TabsList aria-label="Agent settings" className="w-max">
        {standardTabs.map(({ id, label }) => <TabsTrigger key={id} value={id} className="flex-none" aria-description={counts[id] ? `${counts[id]} ${counts[id] === 1 ? "issue" : "issues"}` : undefined}>{label}<IssueCount count={counts[id]} /></TabsTrigger>)}
      </TabsList></div>
      {standardTabs.map(({ id }) => <TabsContent key={id} value={id} className="m-0 min-h-0 flex-1 overflow-auto p-4">
        <UnplacedIssues />{panels[id]}
      </TabsContent>)}
    </Tabs>
  </>;
}
