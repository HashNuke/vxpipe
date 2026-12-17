import { KeypadSection } from "./keypad-section";
import { ParticipantSource } from "./participant-source";
import { useLayoutEffect, useRef, useState } from "react";
import { Bot, Trash2 } from "lucide-react";
import { Button } from "../components/ui/button";
import { Dialog, DialogContent, DialogDescription, DialogFooter, DialogHeader, DialogTitle } from "../components/ui/dialog";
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
  const tabs = standardTabs;
  const [active, setActive] = useState<AgentInspectorTab>("prompt");
  const [deleting, setDeleting] = useState(false);
  const tabBar = useRef<HTMLDivElement>(null);
  useLayoutEffect(() => { tabBar.current?.querySelector<HTMLElement>('[role="tab"][data-state="active"]')?.scrollIntoView({ block: "nearest", inline: "nearest" }); }, [tab, active]);
  const { document, onChange } = props;
  const counts = issueCounts(document.source, props.issues ?? []).tabs[participantKey] ?? {};
  return <InspectorIssues source={document.source} issues={props.issues} request={props.focusRequest} nodeId={participantKey} tab={tab ?? active}><aside className="flex h-full min-h-0 w-full flex-col overflow-hidden bg-background">
    <ParticipantSource {...props} catalog={catalog} participantKey={participantKey} heading={<><Bot className="h-3.5 w-3.5" /><span>Agent</span></>}
      actions={<Button variant="outline" size="icon-sm" aria-label="Delete participant" disabled={document.readOnly} onClick={() => setDeleting(true)}><Trash2 className="h-4 w-4" /></Button>}>
    <div className="shrink-0 px-4 pb-2"><ParticipantNameField document={document} onChange={onChange} issues={props.issues} participantKey={participantKey} /></div>
    <Tabs value={tab ?? active} onValueChange={(value) => { setActive(value as AgentInspectorTab); onTabChange?.(value as AgentInspectorTab); }} className="min-h-0 flex-1 gap-0">
      <div ref={tabBar} className="shrink-0 overflow-x-auto border-b px-4 py-3"><TabsList aria-label="Agent settings" className="w-max">
        {tabs.map(({ id, label }) => <TabsTrigger key={id} value={id} className="flex-none" aria-description={counts[id] ? `${counts[id]} ${counts[id] === 1 ? "issue" : "issues"}` : undefined}>{label}<IssueCount count={counts[id]} /></TabsTrigger>)}
      </TabsList></div>
      {tabs.map(({ id }) => <TabsContent key={id} value={id} className="m-0 min-h-0 flex-1 overflow-auto p-4">
        <UnplacedIssues />{id === "guardrails" ? <GuardrailsPanel {...props} participantKey={participantKey} />
          : id === "prompt" ? <AgentPromptPanel {...props} participantKey={participantKey} catalog={lookups.toolCatalog} />
          : id === "voice" ? <AgentModelsPanel {...props} participantKey={participantKey} catalog={catalog} />
          : id === "variables" ? <div key={participantKey} className="space-y-6">
            <SectionPermissionMatrix {...props} agentKey={participantKey} />
            <KeypadSection {...props} participantKey={participantKey} />
          </div>
          : id === "transfers" ? <AgentTransfersPanel {...props} participantKey={participantKey} />
          : id === "tools" ? <AgentToolsPanel key={participantKey} {...props} participantKey={participantKey} integrations={lookups.mcpIntegrations} catalog={lookups.toolCatalog} />
          : <MediaPolicyFields {...props} participantKey={participantKey} />}
      </TabsContent>)}
    </Tabs>
    </ParticipantSource>
    <Dialog open={deleting} onOpenChange={setDeleting}><DialogContent><DialogHeader><DialogTitle>Delete {effectiveParticipantName(document.source, participantKey)}?</DialogTitle><DialogDescription>Remove this agent and its references from transfers, routes and overrides. If it handles the call, choose a new handler before saving.</DialogDescription></DialogHeader><DialogFooter>
      <Button variant="outline" onClick={() => setDeleting(false)}>Cancel</Button><Button variant="destructive" disabled={document.readOnly} onClick={() => { onChange(removeParticipant(document, participantKey)); setDeleting(false); onRemoved?.(); }}>Delete participant</Button>
    </DialogFooter></DialogContent></Dialog>
  </aside></InspectorIssues>;
}
