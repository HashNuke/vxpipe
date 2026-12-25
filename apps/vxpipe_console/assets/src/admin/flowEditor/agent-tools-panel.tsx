import { Fragment, useState, type ReactNode } from "react";
import { Badge } from "../components/ui/badge";
import type { ToolSelection } from "./types";
import { setTransfer } from "./participants";
import { CircleAlert, RotateCwFadingClock, Pencil, Plus, Trash2 } from "lucide-react";
import { Button } from "../components/ui/button";
import { Item, ItemActions, ItemContent, ItemDescription, ItemFooter, ItemGroup, ItemSeparator, ItemTitle } from "../components/ui/item";
import { Tooltip, TooltipContent, TooltipProvider, TooltipTrigger } from "../components/ui/tooltip";
import { useIssueField, useIssueRequest } from "./issue-context";
import { AddToolsModal } from "./add-tools-modal";
import { EditToolModal } from "./edit-tool-modal";
import { fieldLabel } from "./tool-edits";
import { DataRequestEditor } from "./data-request-editor";
import { TransferToolEditor } from "./transfer-tool-editor";
import { agent, setTools } from "./edits";
import { effectiveParticipantName } from "./participant-names";
import { integrationLabel, type InspectorProps, type ToolCatalog } from "./inspectorTypes";

export function AgentToolsPanel({ participantKey, integrations, catalog, ...props }: InspectorProps & { participantKey: string; integrations: string[]; catalog?: ToolCatalog }) {
  const [editing, setEditing] = useState<{ name?: string } | null>(null);
  const custom = catalog?.webhooks !== undefined;
  const pickerCatalog = catalog ? { ...catalog, tools: [
    ...(custom ? [{ type: "platform" as const, tool: "data_request", description: "Request live call data from an external app." }] : []),
    ...catalog.tools.filter(item => item.type !== "platform" || item.tool !== "data_request"),
  ] } : catalog;
  const request = useIssueRequest();
  const [dismissedRequest, setDismissedRequest] = useState<number>();
  const participant = agent(props.document.flowDefinition, participantKey);
  const configured = participant.tools ?? {};
  const destinations = participant.transfers ?? [];
  const hasTransfer = destinations.length > 0;
  const tools: Record<string, ToolSelection> = hasTransfer ? { ...configured, transfer: { type: "platform", tool: "transfer" } } : configured;
  function label(name: string, tool: ToolSelection) {
    if (tool.type !== "mcp" || !tool.integration) return name;
    const server = catalog ? integrationLabel(catalog, tool.integration) : tool.integration;
    return `${server} · ${tool.tool}`;
  }
  function remove(name: string) {
    if (hasTransfer && name === "transfer") {
      props.onChange(destinations.reduce((doc, destination) => setTransfer(doc, participantKey, destination, false), props.document));
    } else {
      props.onChange(setTools(props.document, participantKey, Object.fromEntries(Object.entries(configured).filter(([key]) => key !== name))));
    }
  }
  const requestedName = request?.path[0] === "participants" && request.path[1] === participantKey && request.path[2] === "tools" ? request.path[3] : undefined;
  const revealed = request && request.id !== dismissedRequest && requestedName && Object.hasOwn(tools, requestedName) ? { name: requestedName } : null;
  const selected = editing ?? revealed;
  const close = () => { setEditing(null); setDismissedRequest(request?.id); };
  return <AgentToolsPanelView participantKey={participantKey} issues={props.issues} readOnly={props.document.readOnly}
    onAdd={() => setEditing({})} onEdit={name => setEditing({ name })} remove={remove}
    rows={Object.entries(tools).map(([name, tool]) => ({
      name,
      label: label(name, tool),
      title: tool.type === "mcp" ? label(name, tool) : `${tool.type} · ${name}`,
      blocking: tool.conversation_mode !== "non_blocking",
      description: custom && tool.type === "platform" && tool.tool === "data_request" ? fieldLabel(tool.settings) : undefined,
      destinations: hasTransfer && name === "transfer"
        ? destinations.map(key => ({ key, name: effectiveParticipantName(props.document.flowDefinition, key) })) : undefined,
    }))}
    dialog={selected && (selected.name === "data_request" && (configured.data_request ? configured.data_request.type === "platform" && configured.data_request.tool === "data_request" : custom) ?
      <DataRequestEditor webhooks={catalog?.webhooks} {...props} participantKey={participantKey} onClose={close} /> :
      selected.name === "transfer" ? <TransferToolEditor {...props} participantKey={participantKey} onClose={close} /> : selected.name !== undefined ? <EditToolModal key={`${selected.name}:${request?.id ?? "manual"}`} {...props} participantKey={participantKey} name={selected.name} catalog={catalog} onClose={close} /> : <AddToolsModal {...props} participantKey={participantKey} integrations={integrations} catalog={pickerCatalog} onSelectPlatform={custom ? { tool: "data_request", open: () => setEditing({ name: "data_request" }) } : undefined} onClose={close} />)}
  />;
}

export function AgentToolsPanelView({ participantKey, issues, readOnly, onAdd, onEdit, remove, rows, dialog }: {
  participantKey: string;
  issues?: InspectorProps["issues"];
  readOnly: boolean;
  onAdd: () => void;
  onEdit: (name: string) => void;
  remove: (name: string) => void;
  rows: {
    name: string;
    label: string;
    title: string;
    blocking: boolean;
    description?: string;
    destinations?: { key: string; name: string }[];
  }[];
  dialog?: ReactNode;
}) {
  return <TooltipProvider><div className="space-y-4">
    <div className="flex items-center justify-between gap-3"><h3 className="text-sm font-medium">Enabled tools</h3><Button variant="secondary" size="sm" disabled={readOnly} onClick={onAdd}><Plus className="h-4 w-4" />Add tool</Button></div>
    <ItemGroup className="rounded-md border border-border/60">{rows.map(({ name, label, title, blocking, description, destinations }, index) => <Fragment key={name}>
      {index > 0 && <ItemSeparator />}<ToolItem path={["participants", participantKey, "tools", name]} issues={issues}>
        <ItemContent className="min-w-0"><ItemTitle className="max-w-full gap-1.5"><span className="min-w-0 wrap-anywhere">{title}</span>{blocking && <Tooltip><TooltipTrigger asChild><button type="button" aria-label={`${label}: Blocking`} className="inline-flex size-6 shrink-0 cursor-help items-center justify-center rounded-sm text-muted-foreground outline-none focus-visible:ring-2 focus-visible:ring-ring"><RotateCwFadingClock aria-hidden className="size-4" /></button></TooltipTrigger><TooltipContent side="top" sideOffset={4}>Blocking</TooltipContent></Tooltip>}</ItemTitle>
          {description !== undefined && <ItemDescription>{description}</ItemDescription>}
          {destinations && <div aria-label="Allowed destinations" className="flex flex-wrap gap-1">
            {destinations.map(({ key, name }) => <Badge variant="outline" key={key}>{name}</Badge>)}
          </div>}</ItemContent>
        <ItemActions><Button variant="ghost" size="icon-sm" aria-label={`Edit ${label}`} disabled={readOnly} onClick={() => onEdit(name)}><Pencil className="h-4 w-4" /></Button><Button variant="ghost" size="icon-sm" aria-label={`Remove ${label}`} disabled={readOnly} onClick={() => remove(name)}><Trash2 className="h-4 w-4" /></Button></ItemActions>
      </ToolItem>
    </Fragment>)}{!rows.length && <Item size="sm"><ItemContent><ItemDescription>No tools enabled for this agent.</ItemDescription></ItemContent></Item>}</ItemGroup>
    {dialog}
  </div></TooltipProvider>;
}

function ToolItem({ path, issues, children }: { path: string[]; issues?: InspectorProps["issues"]; children: ReactNode }) {
  const { ref, errors } = useIssueField(path, issues, false);
  return <Item size="sm" ref={ref} tabIndex={-1} data-field-path={JSON.stringify(path)}>
    {children}
    {errors.length > 0 && <ItemFooter role="alert" className="min-w-0 items-start justify-start rounded-md bg-destructive/10 px-3 py-2 text-xs leading-5 text-destructive">
      <CircleAlert aria-hidden className="mt-0.5 size-4 shrink-0" />
      <div className="min-w-0 space-y-1 wrap-anywhere">
        {errors.map((issue, index) => <p key={index}>{issue.reason}</p>)}
      </div>
    </ItemFooter>}
  </Item>;
}
