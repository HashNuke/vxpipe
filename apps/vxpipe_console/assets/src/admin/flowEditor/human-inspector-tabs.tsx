import { useState, type ReactNode } from "react";
import type { InspectorProps } from "./inspectorTypes";
import { IssueCount } from "./issue-count";
import { issueCounts } from "./issues";
import { InspectorIssues, UnplacedIssues } from "./issue-scope";
import { Tabs, TabsContent, TabsList, TabsTrigger } from "../components/ui/tabs";

export type HumanInspectorTab = "connection" | "voice" | "data" | "presence";
export function HumanInspectorTabs({ connection, voice, data, presence, tab, onTabChange, document, issues, focusRequest, nodeId }: Pick<InspectorProps, "document" | "issues" | "focusRequest"> & { nodeId: string; connection: ReactNode; voice: ReactNode; data: ReactNode; presence: ReactNode; tab?: HumanInspectorTab; onTabChange?: (tab: HumanInspectorTab) => void }) {
  const [active, setActive] = useState<HumanInspectorTab>("connection");
  const counts = issueCounts(document.flowDefinition, issues ?? []).tabs[nodeId] ?? {};
  return <InspectorIssues flowDefinition={document.flowDefinition} issues={issues} request={focusRequest} nodeId={nodeId} tab={tab ?? active}>
    <HumanInspectorTabsView {...{ connection, voice, data, presence, counts }} active={tab ?? active}
      onTabChange={next => { setActive(next); onTabChange?.(next); }} />
  </InspectorIssues>;
}

export function HumanInspectorTabsView({ connection, voice, data, presence, active, onTabChange, counts }: {
  connection: ReactNode;
  voice: ReactNode;
  data: ReactNode;
  presence: ReactNode;
  active: HumanInspectorTab;
  onTabChange: (tab: HumanInspectorTab) => void;
  counts: Partial<Record<HumanInspectorTab, number>>;
}) {
  return <Tabs value={active} onValueChange={value => onTabChange(value as HumanInspectorTab)} className="min-h-0 flex-1 gap-0">
    <div className="shrink-0 overflow-x-auto border-b px-4 py-3"><TabsList aria-label="Agent settings tabs" className="w-max">
      {(["connection", "voice", "data", "presence"] as const).map((key) => <TabsTrigger key={key} value={key} className="flex-none" aria-description={counts[key] ? `${counts[key]} ${counts[key] === 1 ? "issue" : "issues"}` : undefined}>{key === "connection" ? "Connection" : key === "voice" ? "Models" : key === "data" ? "Data" : "Media"}<IssueCount count={counts[key]} /></TabsTrigger>)}
    </TabsList></div>
    <TabsContent value="connection" className="m-0 min-h-0 flex-1 overflow-auto p-4"><UnplacedIssues />{connection}</TabsContent>
    <TabsContent value="voice" className="m-0 min-h-0 flex-1 overflow-auto p-4"><UnplacedIssues />{voice}</TabsContent>
    <TabsContent value="data" className="m-0 min-h-0 flex-1 overflow-auto p-4"><UnplacedIssues />{data}</TabsContent>
    <TabsContent value="presence" className="m-0 min-h-0 flex-1 overflow-auto p-4"><UnplacedIssues />{presence}</TabsContent>
  </Tabs>;
}
