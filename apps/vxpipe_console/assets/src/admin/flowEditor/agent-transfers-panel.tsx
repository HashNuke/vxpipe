import { useState } from "react";
import { Bot, UserRound, Plus, Search, Trash2 } from "lucide-react";
import { Button } from "../components/ui/button";
import { Input } from "../components/ui/input";
import { Popover, PopoverContent, PopoverTrigger } from "../components/ui/popover";
import { IssueAnchor } from "./issue-anchor";
import { agent } from "./edits";
import type { InspectorProps } from "./inspectorTypes";
import { isTransferDestination, setTransfer } from "./participants";
import { effectiveParticipantName } from "./participant-names";

export function AgentTransfersPanel({ document, onChange, issues, participantKey }: InspectorProps & { participantKey: string }) {
  const target = agent(document.flowDefinition, participantKey);
  const transfers = target.transfers ?? [];
  const destinations = Object.entries(document.flowDefinition.participants)
    .filter(([key]) => key !== participantKey && !transfers.includes(key) && isTransferDestination(document.flowDefinition, key))
    .map(([key, value]) => ({ key, isAgent: value.type === "agent", name: effectiveParticipantName(document.flowDefinition, key) }));
  return <AgentTransfersPanelView {...{ issues, participantKey, destinations }} readOnly={document.readOnly}
    transfers={transfers.map(key => ({
      key,
      name: effectiveParticipantName(document.flowDefinition, key),
      missing: !Object.hasOwn(document.flowDefinition.participants, key) || !document.flowDefinition.participants[key],
    }))}
    onTransfer={(key, enabled) => onChange(setTransfer(document, participantKey, key, enabled))} />;
}

export function AgentTransfersPanelView({ issues, participantKey, destinations, transfers, readOnly, onTransfer }: {
  issues?: InspectorProps["issues"];
  participantKey: string;
  destinations: { key: string; name: string; isAgent: boolean }[];
  transfers: { key: string; name: string; missing: boolean }[];
  readOnly: boolean;
  onTransfer: (key: string, enabled: boolean) => void;
}) {
  const [open, setOpen] = useState(false);
  const [query, setQuery] = useState("");
  const path = ["participants", participantKey];
  const available = destinations
    .filter(({ key, name }) => key.toLowerCase().includes(query.trim().toLowerCase()) || name.toLowerCase().includes(query.trim().toLowerCase()))
    .sort((a, b) => a.name.localeCompare(b.name) || a.key.localeCompare(b.key));
  return <div className="space-y-5">
    <section className="space-y-3" aria-label="Allowed destinations">
      <div className="flex items-center justify-between gap-3"><h3 className="text-sm font-medium">Allowed destinations</h3>
        <Popover open={open} onOpenChange={(open) => { setOpen(open); if (!open) setQuery(""); }}><PopoverTrigger asChild><Button variant="secondary" size="sm" disabled={readOnly}><Plus className="h-4 w-4" />Add destination</Button></PopoverTrigger>
          <PopoverContent align="end" className="w-80 max-w-[calc(100vw-2rem)] p-2">
            <div className="mb-2 flex items-center gap-2"><Search className="h-4 w-4 shrink-0 text-muted-foreground" /><Input value={query} onChange={(event) => setQuery(event.target.value)} placeholder="Search destinations" aria-label="Search destinations" /></div>
            <div className="max-h-60 overflow-auto">{available.map(({ key, isAgent, name }) => {
              const Icon = isAgent ? Bot : UserRound;
              return <Button key={key} variant="ghost" className="h-auto w-full justify-start gap-3 px-2 py-2 text-left" aria-label={`Add ${name}`} onClick={() => { onTransfer(key, true); setOpen(false); setQuery(""); }}>
                <Icon className="h-4 w-4 shrink-0 text-muted-foreground" /><span className="min-w-0 wrap-anywhere whitespace-normal font-medium">{name}</span>
              </Button>;
            })}{!available.length && <p className="px-3 py-6 text-center text-sm text-muted-foreground">No destinations match. Add an agent or change the search.</p>}</div>
          </PopoverContent>
        </Popover>
      </div>
      {transfers.map(({ key, name, missing }, index) => {
        return <IssueAnchor key={`${key}:${index}`} className="rounded-md border border-border/70 bg-card p-3" path={[...path, "transfers", String(index)]} issues={issues}>
          <div className="flex items-center justify-between gap-3"><div className="min-w-0"><p className="wrap-anywhere text-sm font-semibold">{name}</p>{missing && <p className="mt-1 wrap-anywhere text-xs text-muted-foreground">Missing agent</p>}</div>
            <Button variant="ghost" size="icon-sm" disabled={readOnly} aria-label={`Remove transfer to ${name}`} onClick={() => onTransfer(key, false)}><Trash2 className="h-4 w-4" /></Button>
          </div>
        </IssueAnchor>;
      })}
      {!transfers.length && <p className="rounded-md border border-dashed p-6 text-center text-sm text-muted-foreground">Add a destination to let this agent transfer the call.</p>}
    </section>
    {issues?.some(({ path: [root, key, field] }) => root === "participants" && key === participantKey && field === "transfer_history") && (
      <IssueAnchor path={[...path, "transfer_history"]} issues={issues} className="text-sm text-muted-foreground">
        {readOnly ? "Agent transfers always start with fresh history." : "Remove the obsolete transfer_history setting in the Agent JSON editor."}
      </IssueAnchor>
    )}
  </div>;
}
