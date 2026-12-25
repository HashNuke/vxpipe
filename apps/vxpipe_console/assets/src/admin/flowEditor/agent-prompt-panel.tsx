import { useId } from "react";
import { ChoiceField, TextField } from "./editor-fields";
import { editSource } from "./editSource";
import { agent, setFirstMessage } from "./edits";
import { isTransferDestination } from "./participants";
import { effectiveParticipantName } from "./participant-names";
import { PromptEditor, type TransferOption, type VariableOption } from "./prompt-editor";
import type { PromptMention } from "./types";
import { promptToolLabel, promptToolOptions } from "./prompt-tools";
import type { InspectorProps, ToolCatalog } from "./inspectorTypes";
import { useIssueField } from "./issue-context";

export function AgentPromptPanel({ document, onChange, issues, participantKey, catalog }: InspectorProps & { participantKey: string; catalog?: ToolCatalog }) {
  const target = agent(document.flowDefinition, participantKey);
  const outgoingHandler = document.flowDefinition.outgoing_call?.handled_by === participantKey;
  const defaultMode = outgoingHandler ? "agent_speaks_first" : "wait_for_input";
  const firstMessage = target.first_message;
  const savedMode = firstMessage?.mode;
  const mode = savedMode === "generated" ? "agent_speaks_first" : savedMode === "fixed" ? "fixed_text" : savedMode;
  const configured = Array.isArray(target.transfers) ? target.transfers : [];
  const transferOptions: TransferOption[] = configured
    .filter((ref) => ref !== participantKey && isTransferDestination(document.flowDefinition, ref))
    .map((ref) => {
      const participant = document.flowDefinition.participants[ref];
      return {
        ref,
        label: effectiveParticipantName(document.flowDefinition, ref),
        kind: participant?.type === "agent" ? "agent" : "human",
      };
    });

  const sections = document.flowDefinition.call_variables?.sections ?? {};
  const grants = target.variable_permissions ?? {};
  const variableOptions: VariableOption[] = Object.entries(sections).flatMap(([section, value]) => {
    if (!Object.hasOwn(grants, section) || !grants[section]?.includes("read")) return [];
    return Object.keys(value.schema.properties ?? {}).map((field) => ({ section, field }));
  });

  const toolOptions = promptToolOptions(document.flowDefinition, participantKey, catalog);

  const getDisplayLabel = (mention: PromptMention) => {
    if (mention.kind === "variable") return mention.text;
    if (mention.kind === "tool") return `@${promptToolLabel(mention.tool_ref, mention.target, catalog)}`;
    if (!Object.hasOwn(document.flowDefinition.participants, mention.participant_ref)) return mention.text;
    return `@${effectiveParticipantName(document.flowDefinition, mention.participant_ref)}`;
  };

  return <AgentPromptPanelView participantKey={participantKey} issues={issues} readOnly={document.readOnly}
    outgoingHandler={outgoingHandler} mode={mode ?? defaultMode}
    firstText={firstMessage?.mode === "fixed_text" || firstMessage?.mode === "fixed" ? firstMessage.text : undefined}
    onMode={(mode) => onChange(setFirstMessage(document, participantKey, mode === defaultMode ? undefined : mode === "fixed_text" ? { mode, text: "" } : mode === "agent_speaks_first" || mode === "wait_for_input" ? { mode } : undefined))}
    onText={text => onChange(setFirstMessage(document, participantKey, { mode: "fixed_text", text }))}
    prompt={{
      value: target.prompt, mentions: target.prompt_mentions ?? [],
      transferOptions, toolOptions, variableOptions, getDisplayLabel,
      onCommit: (prompt, mentions) => onChange(editSource(document, (flowDefinition) => {
          const next = agent(flowDefinition, participantKey);
          next.prompt = prompt;
          if (mentions.length) next.prompt_mentions = mentions;
          else delete next.prompt_mentions;
        })),
    }} />;
}

export function AgentPromptPanelView({ participantKey, issues, readOnly, prompt, mode, outgoingHandler,
  firstText, onMode, onText }: {
  participantKey: string;
  issues?: InspectorProps["issues"];
  readOnly: boolean;
  prompt: Pick<React.ComponentProps<typeof PromptEditor>, "value" | "mentions" | "transferOptions" | "toolOptions" | "variableOptions" | "getDisplayLabel" | "onCommit">;
  mode: string;
  outgoingHandler: boolean;
  firstText?: string;
  onMode: (mode: string) => void;
  onText: (text: string) => void;
}) {
  const helpId = useId();
  const path = ["participants", participantKey];
  const { ref, errors } = useIssueField([...path, "prompt"], issues ?? []);
  const { ref: mentionRef, errors: mentionErrors } = useIssueField([...path, "prompt_mentions"], issues ?? []);

  return <fieldset disabled={readOnly} className="space-y-5">
    <div ref={ref} tabIndex={-1} className="space-y-2 outline-none focus-visible:ring-2 focus-visible:ring-ring" data-field-path={JSON.stringify([...path, "prompt"])}>
      <div ref={mentionRef} tabIndex={-1}><PromptEditor key={participantKey} invalid={errors.length + mentionErrors.length > 0} describedBy={helpId} readOnly={readOnly} {...prompt} /></div>
      <div id={helpId} className="space-y-1 text-xs">
        <p className="text-muted-foreground">Describe how this agent should handle the conversation. Use at least 100 characters.</p>
        {errors.map((issue, index) => <p className="text-destructive" key={`prompt-${index}`}>{issue.reason}</p>)}
        {mentionErrors.map((issue, index) => <p className="text-destructive" key={`mention-${index}`}>{issue.reason}</p>)}
      </div>
    </div>
    <ChoiceField label="First message" path={[...path, "first_message", "mode"]} issues={issues} disabled={readOnly} value={mode}
      choices={[{ value: "wait_for_input", label: "Wait for input" }, { value: "agent_speaks_first", label: "Agent speaks first" }, { value: "fixed_text", label: "Fixed text" }]}
      hint={outgoingHandler ? "This agent speaks first by default." : "This agent waits for input by default."}
      onChange={onMode} />
    {mode === "fixed_text" && <TextField label="First message text" path={[...path, "first_message", "text"]} issues={issues} disabled={readOnly} value={firstText ?? ""} multiline
      onChange={onText} />}
  </fieldset>;
}
