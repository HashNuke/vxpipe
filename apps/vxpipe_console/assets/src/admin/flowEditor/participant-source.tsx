import { useState, type ReactNode } from "react";
import { Code } from "lucide-react";
import { Button } from "../components/ui/button";
import { JsonEditor } from "./json-editor";
import { useJsonDrafts } from "./json-drafts";
import { effectiveParticipantName } from "./participant-names";
import { stringifySourceJson } from "./source-json";
import { useApplyJson } from "./json-catalog";
import type { ModelCatalog } from "../modelCatalog";
import type { InspectorProps } from "./inspectorTypes";

export function ParticipantSource({ document, onChange, participantKey, catalog, heading, actions, children, focusRequest }: InspectorProps & {
  participantKey: string; catalog?: ModelCatalog; heading: ReactNode; actions?: ReactNode; children: ReactNode;
}) {
  const { drafts, setDraft } = useJsonDrafts();
  const scope = `participant:${participantKey}`;
  const draft = drafts[scope];
  const [view, setView] = useState<{ key: string; json: boolean; request?: number }>();
  const json = focusRequest && view?.request !== focusRequest.id ? false : view?.key === participantKey ? view.json : !!draft;
  const apply = useApplyJson(document, catalog ?? {}, onChange, json, participantKey);
  const value = Object.hasOwn(document.flowDefinition.participants, participantKey) ? stringifySourceJson(document.flowDefinition.participants[participantKey], 2)! : "";
  return <ParticipantSourceView {...{ heading, actions, children, json }} hasDraft={!!draft} readOnly={document.readOnly}
    name={json ? effectiveParticipantName(document.flowDefinition, participantKey) : ""}
    onToggle={() => setView({ key: participantKey, json: !json, request: focusRequest?.id })}
    editor={<JsonEditor key={participantKey} label="Agent JSON" value={value} draft={draft} readOnly={document.readOnly}
        onDraftChange={(draft) => setDraft(scope, draft)} onApply={apply} />} />;
}

export function ParticipantSourceView({ heading, actions, children, json, hasDraft, readOnly, name, onToggle, editor }: {
  heading: ReactNode;
  actions?: ReactNode;
  children: ReactNode;
  json: boolean;
  hasDraft: boolean;
  readOnly: boolean;
  name: string;
  onToggle: () => void;
  editor: ReactNode;
}) {
  return <>
    <div className="flex shrink-0 items-center justify-between gap-3 p-4 pb-2">
      <div className="flex min-w-0 items-center gap-2 text-xs font-medium uppercase tracking-wide text-muted-foreground">{heading}</div>
      <div className="flex items-center gap-1">
        <Button variant="outline" size="sm" className="aria-pressed:border-primary aria-pressed:bg-selection aria-pressed:text-primary" aria-label="Agent JSON" aria-pressed={json} onClick={onToggle}><Code className="h-4 w-4" />JSON{hasDraft ? " •" : ""}</Button>
        {actions}
      </div>
    </div>
    {json ? <div className="flex min-h-0 flex-1 flex-col gap-3 overflow-auto p-4">
      <div><h3 className="break-all text-sm font-semibold">{name}</h3><p className="mt-1 text-xs text-muted-foreground">{readOnly ? "Agent JSON is read-only." : "Edit this agent, including model and provider options."}</p></div>
      {editor}
    </div> : children}
  </>;
}
