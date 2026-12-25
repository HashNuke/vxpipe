import { ChoiceField, TextField } from "./editor-fields";
import { editSource } from "./editSource";
import { participant } from "./edits";
import type { InspectorProps } from "./inspectorTypes";
import type { Connection } from "./types";

export function ConnectionFields({ document, onChange, issues, participantKey }: InspectorProps & { participantKey: string }) {
  const target = participant(document.flowDefinition, participantKey);
  if (target.type !== "human") return null;
  const connection = target.connection;
  const outgoing = document.flowDefinition.outgoing_call?.callee === participantKey;
  const reference = connection.number_from_variable;
  const numberSource = reference ? "variable" : Object.hasOwn(connection, "number") || !outgoing ? "fixed" : "request";
  const sections = document.flowDefinition.call_variables?.sections ?? {};
  const section = reference && Object.hasOwn(sections, reference.section) ? sections[reference.section] : undefined;
  const variables = Object.entries(section?.schema.properties ?? {}).filter(([, schema]) =>
    schema.type === "string" || (Array.isArray(schema.type) && schema.type.includes("string")),
  );

  function change(edit: (next: Connection) => void) {
    onChange(editSource(document, (flowDefinition) => {
      const target = participant(flowDefinition, participantKey);
      if (target.type === "human") edit(target.connection);
    }));
  }

  return <ConnectionFieldsView {...{ participantKey, issues, outgoing, numberSource, reference }}
    readOnly={document.readOnly}
    number={connection.number}
    sections={Object.keys(sections)} variables={variables.map(([key]) => key)}
    onNumberSource={(mode) => change((next) => {
      delete next.number;
      delete next.number_from_variable;
      if (mode === "fixed") next.number = "";
      else if (mode === "variable") next.number_from_variable = { section: "", variable: "" };
    })}
    onNumber={(number) => change((next) => { next.number = number; })}
    onSection={(section) => change((next) => { next.number_from_variable = { section, variable: "" }; })}
    onVariable={(variable) => change((next) => { next.number_from_variable = { section: reference?.section ?? "", variable }; })}
  />;
}

type ConnectionFieldsViewProps = {
  participantKey: string;
  issues?: InspectorProps["issues"];
  readOnly: boolean;
  outgoing: boolean;
  number?: string;
  numberSource: "fixed" | "request" | "variable";
  reference?: Connection["number_from_variable"];
  sections: string[];
  variables: string[];
  onNumberSource: (mode: string) => void;
  onNumber: (number: string) => void;
  onSection: (section: string) => void;
  onVariable: (variable: string) => void;
};

export function ConnectionFieldsView({
  participantKey, issues, readOnly, outgoing, number, numberSource, reference, sections, variables,
  onNumberSource, onNumber, onSection, onVariable,
}: ConnectionFieldsViewProps) {
  const path = ["participants", participantKey, "connection"];
  return <>
    <ChoiceField label={outgoing ? "Number source" : "Call to"} path={path} exactIssuePath
      value={numberSource} issues={issues} disabled={readOnly}
      choices={[
        { value: "fixed", label: "Fixed number" },
        outgoing ? { value: "request", label: "Outgoing request (to)" } : { value: "variable", label: "Call variable" },
      ]}
      onChange={onNumberSource} />
    {numberSource === "fixed" && <TextField label={outgoing ? "Phone number" : "Phone number to dial"}
      path={[...path, "number"]} value={number ?? ""} issues={issues} disabled={readOnly}
      hint="Use the full international number, for example +15550001000." onChange={onNumber} />}
    {numberSource === "request" && <p className="text-xs text-muted-foreground">Each outgoing call request must supply its destination.</p>}
    {numberSource === "variable" && <>
      <ChoiceField label="Variable section" path={[...path, "number_from_variable", "section"]}
        value={reference?.section ?? ""} issues={issues} disabled={readOnly}
        choices={[{ value: "", label: "Choose a section" }, ...sections.map((key) => ({ value: key, label: key }))]}
        onChange={onSection} />
      <ChoiceField label="Phone variable" path={[...path, "number_from_variable", "variable"]}
        value={reference?.variable ?? ""} issues={issues} disabled={readOnly}
        choices={[{ value: "", label: "Choose a string variable" }, ...variables.map((key) => ({ value: key, label: key }))]}
        onChange={onVariable}
        hint="The variable must contain an international phone number. Agents cannot have write access to its section." />
    </>}
  </>;
}
