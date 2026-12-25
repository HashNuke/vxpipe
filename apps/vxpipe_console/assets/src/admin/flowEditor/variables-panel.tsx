import { useRef, useState } from "react";
import { Eye, List, Pencil, Plus, Trash2 } from "lucide-react";
import { Button } from "../components/ui/button";
import { VariableModal } from "./variable-modal";
import { VariableSectionModal } from "./variable-section-modal";
import { IssueAnchor } from "./issue-anchor";
import { useIssueRequest } from "./issue-context";
import { removeSection, removeVariableField } from "./variables";
import type { InspectorProps } from "./inspectorTypes";

type Editing = { kind: "section"; name?: string } | { kind: "variable"; section: string; name?: string };

export function VariablesPanel(props: InspectorProps) {
  const { document, onChange, issues } = props;
  const sections = document.flowDefinition.call_variables?.sections ?? {};
  const [editing, setEditing] = useState<Editing | null>(null);
  const trigger = useRef<HTMLButtonElement | null>(null);
  const addTrigger = useRef<HTMLButtonElement | null>(null);
  const request = useIssueRequest();
  const [dismissedRequest, setDismissedRequest] = useState<number>();
  const requestedSection = request?.path[0] === "call_variables" && request.path[1] === "sections" ? request.path[2] : undefined;
  const requestedName = request?.path[3] === "schema" && request.path[4] === "properties" ? request.path[5] : undefined;
  const revealed: Editing | null = request && request.id !== dismissedRequest && requestedSection && Object.hasOwn(sections, requestedSection)
    ? requestedName && Object.hasOwn(sections[requestedSection]!.schema.properties ?? {}, requestedName)
      ? { kind: "variable", section: requestedSection, name: requestedName }
      : { kind: "section", name: requestedSection }
    : null;
  const selected = editing ?? revealed;
  const modal = { ...props, returnFocus: () => (trigger.current?.isConnected ? trigger.current : addTrigger.current)?.focus(), onClose: () => { setEditing(null); setDismissedRequest(request?.id); } };
  return <VariablesPanelView readOnly={document.readOnly} issues={issues} addTrigger={addTrigger}
    sections={Object.entries(sections).map(([key, section]) => ({
      key,
      fields: Object.entries(section.schema.properties ?? {}).map(([name, schema]) => ({
        name,
        type: Array.isArray(schema.type) ? schema.type.join(" or ") : schema.type ?? "Any type",
        required: section.schema.required?.includes(name) ?? false,
      })),
    }))}
    onEdit={(item, button) => { trigger.current = button; setEditing(item); }}
    onRemoveSection={key => onChange(removeSection(document, key))}
    onRemove={(key, name) => onChange(removeVariableField(document, key, name))}
    dialog={<>
      {selected?.kind === "variable" && <VariableModal key={`${selected.section}:${selected.name ?? "new"}:${request?.id ?? "manual"}`} {...modal} sectionKey={selected.section} previousName={selected.name} />}
      {selected?.kind === "section" && <VariableSectionModal key={`${selected.name ?? "new"}:${request?.id ?? "manual"}`} {...modal} previousName={selected.name} />}
    </>} />;
}

export function VariablesPanelView({ sections, readOnly, issues, addTrigger, onEdit, onRemoveSection, onRemove, dialog }: {
  sections: { key: string; fields: { name: string; type: string; required: boolean }[] }[];
  readOnly: boolean;
  issues?: InspectorProps["issues"];
  addTrigger?: React.Ref<HTMLButtonElement>;
  onEdit: (item: Editing, button: HTMLButtonElement) => void;
  onRemoveSection: (key: string) => void;
  onRemove: (key: string, name: string) => void;
  dialog?: React.ReactNode;
}) {
  return <div className="space-y-3">
    <div className="flex items-center justify-between gap-3"><h3 className="text-sm font-semibold">Call variables</h3><Button ref={addTrigger} variant="outline" size="sm" disabled={readOnly} onClick={(event) => onEdit({ kind: "section" }, event.currentTarget)}><Plus />Add section</Button></div>
    <p className="text-xs text-muted-foreground">This is the information your agents collect. Configure access in each agent’s Data tab.</p>
    {!sections.length && <p className="rounded-md border border-dashed p-6 text-center text-sm text-muted-foreground">Add a section to define the information agents can collect and share.</p>}
    {sections.map(({ key, fields }) => <section key={key} aria-label={`Section ${key}`} className="min-w-0 rounded-md border border-border bg-card">
      <IssueAnchor path={["call_variables", "sections", key]} issues={issues} className="rounded-t-md border-b border-border bg-muted/70 px-2 py-1">
        <div className="flex items-center gap-2"><List aria-hidden="true" className="size-4 shrink-0 text-muted-foreground" /><h4 className="min-w-0 flex-1 wrap-anywhere text-sm font-semibold">{key}</h4>
          <Button variant="ghost" size="icon" className="size-7" disabled={readOnly} aria-label={`Add variable to section ${key}`} title="Add variable" onClick={(event) => onEdit({ kind: "variable", section: key }, event.currentTarget)}><Plus /></Button>
          <Button variant="ghost" size="icon" className="size-7" aria-label={`${readOnly ? "View" : "Edit"} section ${key}`} onClick={(event) => onEdit({ kind: "section", name: key }, event.currentTarget)}>{readOnly ? <Eye /> : <Pencil />}</Button>
          <Button variant="ghost" size="icon" className="size-7" disabled={readOnly} aria-label={`Remove section ${key}`} onClick={() => onRemoveSection(key)}><Trash2 /></Button></div>
      </IssueAnchor>
      <ul className="divide-y divide-border">
        {fields.map(({ name, type, required }) => <li key={name}>
          <IssueAnchor path={["call_variables", "sections", key, "schema", "properties", name]} issues={issues}>
            <div className="flex min-w-0 items-center gap-2 py-1 pr-2 pl-7">
              <div className="flex min-w-0 flex-1 flex-wrap items-baseline gap-x-2"><p className="wrap-anywhere font-mono text-sm font-medium">{name}</p><p className="text-xs text-muted-foreground">{type}{required ? " · Required" : " · Optional"}</p></div>
              <Button variant="ghost" size="icon" className="size-7" aria-label={`${readOnly ? "View" : "Edit"} ${key} / ${name}`} onClick={(event) => onEdit({ kind: "variable", section: key, name }, event.currentTarget)}>{readOnly ? <Eye /> : <Pencil />}</Button>
              <Button variant="ghost" size="icon" className="size-7" disabled={readOnly} aria-label={`Remove ${key} / ${name}`} onClick={() => onRemove(key, name)}><Trash2 /></Button>
            </div>
          </IssueAnchor>
        </li>)}
      </ul>
      {!fields.length && <p className="py-2 pr-2 pl-7 text-sm text-muted-foreground">No variables yet. Add the first variable to this section.</p>}
      <div className="border-t border-border py-1 pr-2 pl-7"><Button variant="outline" size="sm" disabled={readOnly} className="h-7 text-xs" aria-label={`Add variable to ${key}`} onClick={(event) => onEdit({ kind: "variable", section: key }, event.currentTarget)}><Plus />Add variable</Button></div>
    </section>)}
    {dialog}
  </div>;
}
