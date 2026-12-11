import type { AgentModelMode } from "./agent-models";
import { ChoiceField } from "./editor-fields";
import type { SourceIssue } from "./types";

type Props = {
  value: AgentModelMode | "inherit"; onInherit?: () => void; path: string[]; issues?: SourceIssue[]; disabled?: boolean; hint?: string; label?: string;
  onSelect: (mode: AgentModelMode) => void;
};

/** Switch only the model type. Participant switches never fetch the catalog or
 * fill selections, and no mode is ever disabled for a missing recommendation:
 * an incomplete path stays a draft issue until the author configures it. */
export function ModelTypeField(props: Props) {
  function change(next: string) {
    if (next === "inherit") {
      props.onInherit?.();
    } else if (next === "llm" || next === "speech_to_speech") {
      props.onSelect(next);
    }
  }

  return <ChoiceField label={props.label ?? "Model type"} layout="inline" path={props.path} issues={props.issues} hint={props.hint}
    disabled={props.disabled} value={props.value} choices={[
      ...(props.onInherit ? [{value: "inherit", label: "Inherit from call settings"}] : []),
      {value: "llm", label: "LLM + Text-to-Speech"},
      {value: "speech_to_speech", label: "Speech-to-Speech"},
    ]} onChange={change} />;
}
