import { canReceiveEntry, staffPhone, unmarkedPhone, transferOnlyMessage } from "./validation";
import { EntryHandlerView, type PhoneRoute } from "./phone-routing";
import { editSource } from "./editSource";
import { effectiveParticipantName } from "./participant-names";
import type { InspectorProps } from "./inspectorTypes";

export function EntryHandlerField({ document, onChange, issues = [] }: InspectorProps) {
  const { source, readOnly } = document;
  const outgoing = Boolean(source.outgoing_call);
  const direction = outgoing ? "outgoing_call" : "incoming_call";
  const block = source.outgoing_call ?? source.incoming_call;
  const handler = block?.handled_by ?? source.entry_receiver ?? "";
  const entry = source.outgoing_call?.callee ?? source.incoming_call?.caller ?? source.entry_caller ?? "";
  const primary = staffPhone(source.participants[handler]);
  const stored = source.incoming_call?.phone_handler;
  const marked = !!source.incoming_call && Object.hasOwn(source.incoming_call, "phone_handler");
  const route = stored && typeof stored === "object" && !Array.isArray(stored) && Object.keys(stored).every(key => key === "fallback") ? stored : undefined;
  const caller = source.participants[entry];
  const inbound = caller?.type === "human" ? caller.connection?.number : undefined;
  const choices = Object.entries(source.participants)
    .filter(([key, participant]) => key !== "__entry__" && key !== entry &&
      (participant.type === "agent" || (!outgoing && participant.type === "human")))
    .map(([value, participant]) => {
      const label = effectiveParticipantName(source, value);
      const number = staffPhone(participant);
      const disabled = participant.type === "human" && !canReceiveEntry(participant.connection) && (!number || number === inbound);
      return { value, disabled, label: disabled ? `${label} (Transfers only)` : label };
    });
  const selected = choices.find(choice => choice.value === handler);
  const resetHandler = !outgoing && !!selected && !selected.disabled && (primary ? !route : marked);
  if (resetHandler) choices.unshift({ value: "", label: "Choose a handler", disabled: true });
  if (!selected) choices.push({ value: handler, label: "Choose a handler", disabled: true });
  function changeHandler(value: string) {
    onChange(editSource(document, (next) => {
      if (next.outgoing_call) next.outgoing_call.handled_by = value;
      else if (next.incoming_call) {
        next.incoming_call.handled_by = value;
        if (staffPhone(next.participants[value])) next.incoming_call.phone_handler = {};
        else delete next.incoming_call.phone_handler;
      }
    }));
  }
  const repair = !selected ? "Choose who will answer this call." : selected.disabled
    ? transferOnlyMessage : primary && !route ? unmarkedPhone : undefined;
  const path = [direction, "handled_by"];
  const fieldIssues = repair && !issues.some(issue => issue.reason === repair && issue.path[0] === direction && issue.path[1] === "handled_by")
    ? [{ code: "invalid_flow", path, reason: repair }, ...issues] : issues;
  function seconds(key: string) {
    const target = source.participants[key];
    const ms = target?.type === "human" ? target.connection?.ring_timeout_ms : undefined;
    return typeof ms === "number" && Number.isFinite(ms) ? ms / 1000 : 30;
  }
  const alternatives: PhoneRoute["alternatives"] = [];
  for (const option of choices) {
    if (option.disabled || option.value === handler) continue;
    const target = source.participants[option.value];
    const number = staffPhone(target);
    if (target?.type === "agent") alternatives.push({ ...option, kind: "agent" });
    else if (number && number !== primary) alternatives.push({ ...option, kind: "phone", seconds: seconds(option.value) });
  }
  const sound = source.wait_sounds === null ? null : source.wait_sounds?.transfer_to_human;
  return <EntryHandlerView path={path} issues={fieldIssues} handler={resetHandler ? "" : handler}
    choices={choices} onHandler={changeHandler} readOnly={readOnly}
    phone={!outgoing && route && primary ? {
      number: primary, seconds: seconds(handler), alternatives, fallback: Object.hasOwn(route, "fallback") ? (typeof route.fallback === "string" && route.fallback) || "(invalid)" : "",
      waitSound: sound === null ? "Silent" : sound ? "Custom wait sound" : "Phone ring",
      onFallback: value => onChange(editSource(document, next => {
        if (next.incoming_call) next.incoming_call.phone_handler = value ? { fallback: value } : {};
      })),
    } : undefined}
    hint={repair ? undefined : outgoing ? "Outgoing calls must be handled by an agent." : "Choose the agent or human who handles the caller."} />;
}
