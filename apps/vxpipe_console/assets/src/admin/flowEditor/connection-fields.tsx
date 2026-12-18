import { incomingNumberFor } from "./incoming-number";
import { ChoiceField, TextField } from "./editor-fields";
import { editSource } from "./editSource";
import { participant } from "./edits";
import { useState } from "react";
import { PhoneConnectionDialog } from "./phone-connection-dialog";
import { useIssueField } from "./issue-context";
import { isTransferDestination } from "./transfer-destination";
import type { InspectorProps, NamedService, PhoneNumberLoader } from "./inspectorTypes";
import type { Connection } from "./types";

export function ConnectionFields({ document, onChange, issues, participantKey, services, loadNumbers, transferPicker }: InspectorProps & { transferPicker?: React.ReactNode; participantKey: string; services: NamedService[]; loadNumbers?: PhoneNumberLoader }) {
  const [phoneOpen, setPhoneOpen] = useState(false);
  const [callerIdOpen, setCallerIdOpen] = useState(false);
  const target = participant(document.source, participantKey);
  if (target.type !== "human") return null;
  const connection = target.connection;
  const outgoing = document.source.outgoing_call?.callee === participantKey;
  const incoming = (document.source.incoming_call?.caller ?? document.source.entry_caller) === participantKey;
  const web = connection.service === "web";
  const transferDestination = isTransferDestination(document.source, participantKey);
  const showCallerId = transferDestination && !web && connection.mode === "dial" && !outgoing && !incoming;
  const selectedService = services.find((item) => item.key === connection.service);
  const sip = connection.sip_credential_id !== undefined || connection.connection_type === "sip";
  const login = services.flatMap(item => item.sip_credentials ?? []).find(item => item.service === connection.service && item.id === connection.sip_credential_id);
  const serviceName = sip ? `Telnyx · SIP · ${login?.username ?? "Unavailable"}` : selectedService?.provider === "twilio" ? "Twilio" : selectedService?.provider === "telnyx" ? "Telnyx" : selectedService?.name ?? connection.service;
  const numberSource = connection.number_from_variable ? "variable" : Object.hasOwn(connection, "number") || !outgoing ? "fixed" : "request";
  const sections = document.source.call_variables?.sections ?? {};
  const reference = connection.number_from_variable;
  const section = reference && Object.hasOwn(sections, reference.section) ? sections[reference.section] : undefined;
  const variables = Object.entries(section?.schema.properties ?? {}).filter(([, schema]) => schema.type === "string" || (Array.isArray(schema.type) && schema.type.includes("string")));
  const callerId = connection.caller_id;
  const callerIdChoice = callerId?.type === "incoming_number" ? "incoming_number" : callerId?.type === "number" ? "number" : "";
  const incomingNumber = incomingNumberFor(connection.service, document.source);
  function change(edit: (next: Connection) => void) {
    onChange(editSource(document, (source) => {
      const target = participant(source, participantKey);
      if (target.type === "human") edit(target.connection);
    }));
  }
  return <ConnectionFieldsView {...{ participantKey, issues, transferPicker, web, incoming, outgoing, serviceName,
    numberSource, reference, showCallerId, callerIdChoice, incomingNumber }} readOnly={document.readOnly}
    number={connection.number} callerNumber={callerId?.type === "number" ? callerId.number : undefined}
    sections={Object.keys(sections)} variables={variables.map(([key]) => key)}
    onPhone={() => setPhoneOpen(true)} onCallerId={() => setCallerIdOpen(true)}
    onWeb={() => change((next) => {
      next.service = "web";
      delete next.sip_credential_id;
      delete next.connection_type;
      next.mode = "receive";
      next.admission = incoming ? "start_call" : "transfer";
      delete next.number;
      delete next.number_from_variable;
      delete next.caller_id;
    })}
    onNumberSource={(mode) => change((next) => {
      delete next.number; delete next.number_from_variable;
      if (mode === "fixed") next.number = "";
      else if (mode === "variable") next.number_from_variable = { section: "", variable: "" };
    })}
    onNumber={(number) => change((next) => { next.number = number; })}
    onSection={(section) => change((next) => { next.number_from_variable = { section, variable: "" }; })}
    onVariable={(variable) => change((next) => { next.number_from_variable = { section: reference?.section ?? "", variable }; })}
    onCallerIdChoice={(mode) => change((next) => {
      if (mode === "incoming_number") next.caller_id = { type: "incoming_number" };
      else if (mode === "number") {
        const current = next.caller_id;
        if (current?.type !== "number" || !current.number) next.caller_id = { type: "number", number: "" };
      } else delete next.caller_id;
    })}
    phoneDialog={phoneOpen && !document.readOnly && <PhoneConnectionDialog services={services} currentService={connection.service} currentLogin={sip ? connection.sip_credential_id ?? "" : undefined} currentNumber={incoming ? connection.number : undefined} incoming={incoming} loadNumbers={loadNumbers}
      staffCallerId={!incoming && !outgoing ? { current: connection.caller_id, incomingNumber: (service) => incomingNumberFor(service, document.source) } : undefined}
      onCancel={() => setPhoneOpen(false)} onSelect={(service, number, choice, loginId) => {
        change((next) => {
          delete next.connection_type;
          if (loginId) next.sip_credential_id = loginId; else delete next.sip_credential_id;
          next.service = service; next.mode = incoming ? "receive" : "dial"; next.admission = incoming || outgoing ? "start_call" : "transfer";
          if (incoming) { next.number = number; delete next.number_from_variable; }
          else if (!outgoing && next.number === undefined && !next.number_from_variable) next.number = "";
          if (choice) next.caller_id = choice; else delete next.caller_id;
        });
        setPhoneOpen(false);
      }} />}
    callerDialog={callerIdOpen && !document.readOnly && showCallerId && <PhoneConnectionDialog services={services} currentService={connection.service} currentLogin={sip ? connection.sip_credential_id ?? "" : undefined} currentNumber={callerId?.type === "number" ? callerId.number : undefined} incoming={false} callerIdMode loadNumbers={loadNumbers} onCancel={() => setCallerIdOpen(false)} onSelect={(service, number) => {
      change((next) => {
        if (typeof number === "string" && number) next.caller_id = { type: "number", number };
      });
      setCallerIdOpen(false);
    }} />}
  />;
}

type ConnectionFieldsViewProps = {
  participantKey: string;
  issues?: InspectorProps["issues"];
  transferPicker?: React.ReactNode;
  phoneDialog?: React.ReactNode;
  callerDialog?: React.ReactNode;
  readOnly: boolean;
  web: boolean;
  incoming: boolean;
  outgoing: boolean;
  serviceName: string;
  number?: string;
  numberSource: "fixed" | "request" | "variable";
  reference?: Connection["number_from_variable"];
  sections: string[];
  variables: string[];
  showCallerId: boolean;
  callerIdChoice: "" | "incoming_number" | "number";
  incomingNumber?: string;
  callerNumber?: string;
  onWeb: () => void;
  onPhone: () => void;
  onCallerId: () => void;
  onNumberSource: (mode: string) => void;
  onNumber: (number: string) => void;
  onSection: (section: string) => void;
  onVariable: (variable: string) => void;
  onCallerIdChoice: (mode: string) => void;
};

export function ConnectionFieldsView({
  participantKey, issues, transferPicker, phoneDialog, callerDialog, readOnly, web, incoming, outgoing,
  serviceName, number, numberSource, reference, sections, variables, showCallerId, callerIdChoice,
  incomingNumber, callerNumber, onWeb, onPhone, onCallerId, onNumberSource, onNumber, onSection,
  onVariable, onCallerIdChoice,
}: ConnectionFieldsViewProps) {
  const path = ["participants", participantKey, "connection"];
  const callerIdPath = [...path, "caller_id"];
  const { ref, errors } = useIssueField(path, issues, false);
  return <div ref={ref} tabIndex={-1} data-field-path={JSON.stringify(path)} className="outline-none focus-visible:ring-2 focus-visible:ring-ring"><fieldset disabled={readOnly} className="space-y-4">
    {transferPicker ?? <fieldset className="space-y-2"><legend className="mb-2 text-sm font-medium">Connection</legend><div className="grid grid-cols-2 gap-2">
      <label className={`flex items-center gap-2 rounded-md border p-2.5 text-sm ${web ? "border-primary bg-primary/10" : "border-border"} ${outgoing ? "opacity-50" : "cursor-pointer"}`}><input type="radio" name={`connection-${participantKey}`} aria-label="Web" checked={web} disabled={readOnly || outgoing} onChange={onWeb} className="accent-primary" /><span className="min-w-0"><span className="block font-medium">Web</span><span className="block text-xs text-muted-foreground">WebRTC</span></span></label>
      <label className={`flex cursor-pointer items-center gap-2 rounded-md border p-2.5 text-sm ${!web ? "border-primary bg-primary/10" : "border-border"}`}><input type="radio" name={`connection-${participantKey}`} aria-label="Phone" checked={!web} disabled={readOnly} onChange={() => {}} onClick={onPhone} className="accent-primary" /><span className="min-w-0"><span className="block font-medium">Phone</span><span className="block truncate text-xs text-muted-foreground">{web ? "—" : `${serviceName} · ${number || "—"}`}</span></span></label>
    </div></fieldset>}
    {phoneDialog}
    {callerDialog}
    {(!transferPicker || web) && <p className="text-xs text-muted-foreground">{incoming ? "This connection accepts the caller and starts the call." : outgoing ? "The selected phone service dials the callee." : web ? "This person joins over the web when a transfer invites them." : "The selected phone service dials this person for a transfer."}</p>}
    {!web && <>
      {!incoming && <ChoiceField label={showCallerId ? "Call to" : "Number source"} path={path} value={numberSource} issues={issues} disabled={readOnly}
        choices={[{ value: "fixed", label: "Fixed number" }, outgoing ? { value: "request", label: "Outgoing request (to)" } : { value: "variable", label: "Call variable" }]}
        onChange={onNumberSource} />}
      {numberSource === "fixed" && !incoming && <TextField label={transferPicker ? "Phone number to dial" : "Phone number"} path={[...path, "number"]} value={number ?? ""} issues={issues} disabled={readOnly} hint="Use the full international number, for example +15550001000. "
        onChange={onNumber} />}
      {numberSource === "request" && <p className="text-xs text-muted-foreground">Each outgoing call request must supply its destination.</p>}
      {numberSource === "variable" && <>
        <ChoiceField label="Variable section" path={[...path, "number_from_variable", "section"]} value={reference?.section ?? ""} issues={issues} disabled={readOnly}
          choices={[{ value: "", label: "Choose a section" }, ...sections.map((key) => ({ value: key, label: key }))]}
          onChange={onSection} />
        <ChoiceField label="Phone variable" path={[...path, "number_from_variable", "variable"]} value={reference?.variable ?? ""} issues={issues} disabled={readOnly}
          choices={[{ value: "", label: "Choose a string variable" }, ...variables.map((key) => ({ value: key, label: key }))]}
          onChange={onVariable}
          hint="The variable must contain an international phone number. Agents cannot have write access to its section." />
      </>}
      {showCallerId && !transferPicker && <>
        <ChoiceField label="Call from" path={callerIdPath} value={callerIdChoice} issues={issues} disabled={readOnly}
          choices={[
            { value: "", label: "Choose caller ID" },
            { value: "incoming_number", label: incomingNumber ? `Same as incoming number (${incomingNumber})` : "Same as incoming number" },
            { value: "number", label: "Another number" },
          ]}
          onChange={onCallerIdChoice} />
        {callerIdChoice === "number" && <>
          {callerNumber ? (
            <div className="flex items-center gap-2">
              <p className="min-w-0 flex-1 truncate text-sm font-medium" aria-label="Selected caller ID number">{callerNumber}</p>
              <button type="button" className="shrink-0 rounded-md border px-2 py-1 text-xs font-medium" disabled={readOnly} onClick={onCallerId}>Choose number</button>
            </div>
          ) : (
            <div className="flex items-center gap-2">
              <button type="button" className="rounded-md border px-2 py-1 text-xs font-medium" disabled={readOnly} onClick={onCallerId}>Choose number</button>
              <p className="text-xs text-muted-foreground">Pick from {serviceName} numbers, including assigned inbound numbers.</p>
            </div>
          )}
          <p className="text-xs text-muted-foreground">Dial from a number the author picked. It must be an exact E.164 match in the selected service’s inventory.</p>
        </>}
        {callerIdChoice === "incoming_number" && <p className="text-xs text-muted-foreground">Dial from the number this flow answers on. Changing the flow’s incoming number moves every staff leg with it.</p>}
      </>}
    </>}
    {errors.map((issue, index) => <p key={index} className="text-xs text-destructive">{issue.reason}</p>)}
  </fieldset></div>;
}
