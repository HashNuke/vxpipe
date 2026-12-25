import { Table, TableBody, TableCell, TableHead, TableHeader, TableRow } from "../components/ui/table";
import { ChoiceField } from "./editor-fields";
import { effectiveParticipantName } from "./participant-names";
import { setSectionPermission } from "./variables";
import type { InspectorProps } from "./inspectorTypes";
export function SectionPermissionMatrix({ document, onChange, issues, agentKey }: InspectorProps & { agentKey?: string }) {
  const declared = document.flowDefinition.call_variables?.sections ?? {};
  const agents = Object.entries(document.flowDefinition.participants).filter(([key, value]) => value.type === "agent" && (!agentKey || key === agentKey));
  const sections = [...new Set([...Object.keys(declared), ...agents.flatMap(([, value]) => value.type === "agent" ? Object.keys(value.variable_permissions ?? {}) : [])])];
  return <SectionPermissionMatrixView issues={issues} readOnly={document.readOnly}
    agents={agents.map(([key]) => ({ key, label: agentKey ? "Access" : effectiveParticipantName(document.flowDefinition, key) }))}
    rows={sections.map(section => ({
      section,
      missing: !Object.hasOwn(declared, section),
      cells: agents.map(([key, participant]) => {
        const grants = participant.type === "agent" ? participant.variable_permissions : undefined;
        const access = grants && Object.hasOwn(grants, section) ? grants[section] : undefined;
        return {
          key,
          name: effectiveParticipantName(document.flowDefinition, key),
          access: access?.some(permission => permission === "write") ? "write" : access?.includes("read") ? "read" : "",
          change: value => onChange(setSectionPermission(document, key, section,
            value === "write" ? ["read", "write"] : value === "read" ? ["read"] : undefined)),
        };
      }),
    }))} />;
}

export function SectionPermissionMatrixView({ issues, readOnly, agents, rows }: {
  issues?: InspectorProps["issues"];
  readOnly: boolean;
  agents: { key: string; label: string }[];
  rows: {
    section: string;
    missing: boolean;
    cells: { key: string; name: string; access: "" | "read" | "write"; change: (value: string) => void }[];
  }[];
}) {
  if (!rows.length) return <p className="text-sm text-muted-foreground">Sections and variables are defined in Call settings → Variables. Once a section exists, its access can be configured here for this agent.</p>;
  return <section className="space-y-3" aria-label="Section permissions"><h3 className="text-sm font-semibold">Section permissions</h3>
    <p className="text-xs text-muted-foreground">Sections and variables are defined in Call settings → Variables. This tab controls which sections this agent can read or write.</p>
    <Table><TableHeader><TableRow><TableHead>Section</TableHead>{agents.map(({ key, label }) =>
      <TableHead key={key}>{label}</TableHead>)}</TableRow></TableHeader><TableBody>
      {rows.map(({ section, missing, cells }) => <TableRow key={section}>
        <TableCell className="align-middle font-medium">{section}{missing && <span className="block text-xs text-destructive">Missing section</span>}</TableCell>
        {cells.map(({ key, name, access, change }) => <TableCell key={key} className="min-w-40 align-middle">
          <ChoiceField label={`${section} access for ${name}`} labelHidden path={["participants", key, "variable_permissions", section]}
            issues={issues} disabled={readOnly} value={access} onChange={change}
            choices={[{ value: "", label: "No access" }, { value: "read", label: "Read", disabled: missing },
              { value: "write", label: "Read and write", disabled: missing }]} />
        </TableCell>)}
      </TableRow>)}
    </TableBody></Table>
  </section>;
}
