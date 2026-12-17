import { Fragment, useLayoutEffect, useRef, useState, type ReactNode } from "react";
import { useKeepInspectorMounted } from "./inspector-viewport";
import { WebhookCopyField } from "../WebhookCopyField";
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
  const [token, setToken] = useState<string>();
  const custom = catalog?.webhooks !== undefined;
  const pickerCatalog = catalog ? { ...catalog, tools: [
    ...(custom ? [{ type: "platform" as const, tool: "data_request", description: "Request live call data from an external app." }] : []),
    ...catalog.tools.filter(item => item.type !== "platform" || item.tool !== "data_request"),
  ] } : catalog;
  const request = useIssueRequest();
  const [dismissedRequest, setDismissedRequest] = useState<number>();
  const participant = agent(props.document.source, participantKey);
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
    if (name === "data_request") setToken(undefined);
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
  return <TooltipProvider><div className="space-y-4">
    <div className="flex items-center justify-between gap-3"><h3 className="text-sm font-medium">Enabled tools</h3><Button variant="secondary" size="sm" disabled={props.document.readOnly} onClick={() => setEditing({})}><Plus className="h-4 w-4" />Add tool</Button></div>
    {token && <NewCallbackToken token={token} dismiss={() => setToken(undefined)} />}
    <ItemGroup className="rounded-md border border-border/60">{Object.entries(tools).map(([name, tool], index) => <Fragment key={name}>
      {index > 0 && <ItemSeparator />}<ToolItem path={["participants", participantKey, "tools", name]} issues={props.issues}>
        <ItemContent className="min-w-0"><ItemTitle className="max-w-full gap-1.5"><span className="min-w-0 wrap-anywhere">{tool.type === "mcp" ? label(name, tool) : `${tool.type} · ${name}`}</span>{tool.conversation_mode !== "non_blocking" && <Tooltip><TooltipTrigger asChild><button type="button" aria-label={`${label(name, tool)}: Blocking`} className="inline-flex size-6 shrink-0 cursor-help items-center justify-center rounded-sm text-muted-foreground outline-none focus-visible:ring-2 focus-visible:ring-ring"><RotateCwFadingClock aria-hidden className="size-4" /></button></TooltipTrigger><TooltipContent side="top" sideOffset={4}>Blocking</TooltipContent></Tooltip>}</ItemTitle>
          {custom && tool.type === "platform" && tool.tool === "data_request" && <ItemDescription>{fieldLabel(tool.settings)}</ItemDescription>}
          {hasTransfer && name === "transfer" && <div aria-label="Allowed destinations" className="flex flex-wrap gap-1">
            {destinations.map(key => <Badge variant="outline" key={key}>{effectiveParticipantName(props.document.source, key)}</Badge>)}
          </div>}</ItemContent>
        <ItemActions><Button variant="ghost" size="icon-sm" aria-label={`Edit ${label(name, tool)}`} disabled={props.document.readOnly} onClick={() => setEditing({ name })}><Pencil className="h-4 w-4" /></Button><Button variant="ghost" size="icon-sm" aria-label={`Remove ${label(name, tool)}`} disabled={props.document.readOnly} onClick={() => remove(name)}><Trash2 className="h-4 w-4" /></Button></ItemActions>
      </ToolItem>
    </Fragment>)}{!Object.keys(tools).length && <Item size="sm"><ItemContent><ItemDescription>No tools enabled for this agent.</ItemDescription></ItemContent></Item>}</ItemGroup>
    {selected && (selected.name === "data_request" && (configured.data_request ? configured.data_request.type === "platform" && configured.data_request.tool === "data_request" : custom) ?
      <DataRequestEditor onToken={setToken} webhooks={catalog?.webhooks} {...props} participantKey={participantKey} onClose={close} /> :
      selected.name === "transfer" ? <TransferToolEditor {...props} participantKey={participantKey} onClose={close} /> : selected.name !== undefined ? <EditToolModal key={`${selected.name}:${request?.id ?? "manual"}`} {...props} participantKey={participantKey} name={selected.name} catalog={catalog} onClose={close} /> : <AddToolsModal {...props} participantKey={participantKey} integrations={integrations} catalog={pickerCatalog} onSelectPlatform={custom ? { tool: "data_request", open: () => setEditing({ name: "data_request" }) } : undefined} onClose={close} />)}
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

function NewCallbackToken({ token, dismiss }: { token: string; dismiss: () => void }) {
  useKeepInspectorMounted();
  const notice = useRef<HTMLElement>(null);
  useLayoutEffect(() => { notice.current?.scrollIntoView({ block: "nearest" }); }, [token]);
  return <section ref={notice} aria-label="New webhook" className="space-y-2 rounded-md border bg-muted/40 p-3">
    <WebhookCopyField secret label="Callback token" value={token}
      hint="You can only see this token once. Copy it before leaving Tools. For the endpoint ID, edit the tool and choose Manage credentials." />
    <Button type="button" size="sm" variant="outline" aria-label="Dismiss callback token" onClick={dismiss}>Dismiss</Button>
  </section>;
}
