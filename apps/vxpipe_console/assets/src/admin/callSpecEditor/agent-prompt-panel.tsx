import { ChoiceField, TextField } from "./editor-fields";
import { editSource } from "./editSource";
import { agent, setFirstMessage } from "./edits";
import type { InspectorProps } from "./inspectorTypes";

export function AgentPromptPanel({ document, onChange, issues, participantKey }: InspectorProps & { participantKey: string }) {
  const target = agent(document.source, participantKey);
  const path = ["participants", participantKey];
  const outgoingHandler = document.source.outgoing_call?.handled_by === participantKey;
  const defaultMode = outgoingHandler ? "agent_speaks_first" : "wait_for_input";
  const firstMessage = target.first_message;
  const savedMode = firstMessage?.mode;
  const mode = savedMode === "generated" ? "agent_speaks_first" : savedMode === "fixed" ? "fixed_text" : savedMode;
  return <fieldset disabled={document.readOnly} className="space-y-5">
    <TextField label="Prompt" path={[...path, "prompt"]} issues={issues} disabled={document.readOnly} value={target.prompt} multiline rows={10} hint="Describe how this agent should handle the conversation. Use at least 100 characters."
      onChange={(prompt) => onChange(editSource(document, (source) => { agent(source, participantKey).prompt = prompt; }))} />
    <ChoiceField label="First message" path={[...path, "first_message", "mode"]} issues={issues} disabled={document.readOnly} value={mode ?? defaultMode}
      choices={[{ value: "wait_for_input", label: "Wait for input" }, { value: "agent_speaks_first", label: "Agent speaks first" }, { value: "fixed_text", label: "Fixed text" }]}
      hint={outgoingHandler ? "This agent speaks first by default." : "This agent waits for input by default."}
      onChange={(mode) => onChange(setFirstMessage(document, participantKey, mode === defaultMode ? undefined : mode === "fixed_text" ? { mode, text: "" } : mode === "agent_speaks_first" || mode === "wait_for_input" ? { mode } : undefined))} />
    {(firstMessage?.mode === "fixed_text" || firstMessage?.mode === "fixed") && <TextField label="First message text" path={[...path, "first_message", "text"]} issues={issues} disabled={document.readOnly} value={firstMessage.text} multiline
      onChange={(text) => onChange(setFirstMessage(document, participantKey, { mode: "fixed_text", text }))} />}
  </fieldset>;
}
