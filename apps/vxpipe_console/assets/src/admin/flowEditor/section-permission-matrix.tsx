import { Table, TableBody, TableCell, TableHead, TableHeader, TableRow } from "../components/ui/table";
import { ChoiceField } from "./editor-fields";
import { effectiveParticipantName } from "./participant-names";
import { setSectionPermission } from "./variables";
import type { InspectorProps } from "./inspectorTypes";
export function SectionPermissionMatrix({ document, onChange, issues, agentKey }: InspectorProps & { agentKey?: string }) {
  const declared = document.source.call_variables?.sections ?? {};
  const agents = Object.entries(document.source.participants).filter(([key, value]) => value.type === "agent" && (!agentKey || key === agentKey));
  const sections = [...new Set([...Object.keys(declared), ...agents.flatMap(([, value]) => value.type === "agent" ? Object.keys(value.variable_permissions ?? {}) : [])])];
  if (!sections.length) return <p className="text-sm text-muted-foreground">Sections and variables are defined in Call settings → Variables. Once a section exists, its access can be configured here for this participant.</p>;
  return <section className="space-y-3" aria-label="Section permissions"><h3 className="text-sm font-semibold">Section permissions</h3>
    <p className="text-xs text-muted-foreground">Sections and variables are defined in Call settings → Variables. This tab controls which sections this participant can read or write.</p>
    <Table><TableHeader><TableRow><TableHead>Section</TableHead>{agents.map(([key]) => <TableHead key={key}>{agentKey ? "Access" : effectiveParticipantName(document.source, key)}</TableHead>)}</TableRow></TableHeader><TableBody>
      {sections.map((section) => <TableRow key={section}><TableCell className="align-middle font-medium">{section}{!Object.hasOwn(declared, section) && <span className="block text-xs text-destructive">Missing section</span>}</TableCell>{agents.map(([key, participant]) => {
        if (participant.type !== "agent") return null;
        const grants = participant.variable_permissions;
        const access = grants && Object.hasOwn(grants, section) ? grants[section] : undefined;
        const agentName = effectiveParticipantName(document.source, key);
        return <TableCell key={key} className="min-w-40 align-middle"><ChoiceField label={`${section} access for ${agentName}`} labelHidden path={["participants", key, "variable_permissions", section]} issues={issues} disabled={document.readOnly}
          value={access?.some((permission) => permission === "write") ? "write" : access?.includes("read") ? "read" : ""}
          choices={[{ value: "", label: "No access" }, { value: "read", label: "Read", disabled: !Object.hasOwn(declared, section) }, { value: "write", label: "Read and write", disabled: !Object.hasOwn(declared, section) }]}
          onChange={(value) => onChange(setSectionPermission(document, key, section, value === "write" ? ["read", "write"] : value === "read" ? ["read"] : undefined))} /></TableCell>;
      })}</TableRow>)}
    </TableBody></Table>
  </section>;
}
