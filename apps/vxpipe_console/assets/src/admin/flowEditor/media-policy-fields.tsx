import { Checkbox } from "../components/ui/checkbox";
import { editSource } from "./editSource";
import { ensureEntry, pruneEntry } from "./entry-settings";
import { Field, ChoiceField } from "./editor-fields";
import { setMediaPolicy } from "./edits";
import type { InspectorProps } from "./inspectorTypes";
import type { MediaPolicy } from "./types";

export function MediaPolicyFields({ document, onChange, issues, participantKey }: InspectorProps & { participantKey: string | null }) {
  const policy = participantKey === null ? document.flowDefinition.media_policy : document.flowDefinition.participants[participantKey]?.while_present;
  const path = participantKey === null ? ["media_policy"] : ["participants", participantKey, "while_present"];
  function change(edit: (next: MediaPolicy) => void) {
    const next = structuredClone(policy ?? {}); edit(next);
    onChange(setMediaPolicy(document, participantKey, Object.keys(next).length ? next : undefined));
  }
  const participant = participantKey !== null;
  const recording = participant ? (policy?.record_audio === false ? "deny" : "") : policy?.record_audio === true ? "on" : "off";
  const transcript = policy?.save_transcripts === undefined ? (participant ? "" : "allow") : policy.save_transcripts ? "allow" : "deny";
  return <MediaPolicyFieldsView {...{ participant, recording, transcript, path, issues }} readOnly={document.readOnly}
    entryRecording={document.flowDefinition.participants.__entry__?.while_present?.record_audio !== false}
    onRecord={next => change(draft => {
      if (participant && next) draft.record_audio = false;
      else if (!participant && next === "on") draft.record_audio = true;
      else delete draft.record_audio;
    })}
    onTranscript={save => change(draft => {
      if (save === undefined) delete draft.save_transcripts;
      else draft.save_transcripts = save;
    })}
    onEntry={checked => onChange(editSource(document, flowDefinition => {
      const entry = ensureEntry(flowDefinition);
      if (checked) delete entry.while_present;
      else entry.while_present = { record_audio: false };
      pruneEntry(flowDefinition);
    }))} />;
}

export function MediaPolicyFieldsView({ participant, recording, transcript, path, issues, readOnly,
  entryRecording, onRecord, onTranscript, onEntry }: {
  participant: boolean;
  recording: "deny" | "" | "on" | "off";
  transcript: "allow" | "deny" | "";
  path: string[];
  issues?: InspectorProps["issues"];
  readOnly: boolean;
  entryRecording: boolean;
  onRecord: (mode: string) => void;
  onTranscript: (save?: boolean) => void;
  onEntry: (checked: boolean) => void;
}) {
  if (participant) {
    return <fieldset disabled={readOnly} className="space-y-5">
      <p className="text-xs text-muted-foreground">These overrides apply while this agent is present. Inherit keeps the call-wide policy. Don&apos;t record silences all tracks while this agent is present.</p>
      <ChoiceField label="Record audio" path={[...path, "record_audio"]} issues={issues} disabled={readOnly}
        layout="responsive-inline" labelClassName="sm:w-36"
        value={recording} choices={[{ value: "", label: "Inherit" }, { value: "deny", label: "Don't record" }]}
        onChange={onRecord} />
      <SaveTranscriptsField value={transcript} path={path} issues={issues} disabled={readOnly} inheritance={[{ value: "", label: "Inherit" }]} onSave={onTranscript} />
    </fieldset>;
  }
  return <fieldset disabled={readOnly} className="space-y-5">
    <p className="text-xs text-muted-foreground">Recording is opt-in. Turn recording on to capture this call as a downloadable Matroska file with one track per connection plus a room track. Off is the default and records nothing. Reconnected connections get suffixed names such as caller-1.</p>
    <ChoiceField label="Record audio" path={[...path, "record_audio"]} issues={issues} disabled={readOnly}
      layout="responsive-inline" labelClassName="sm:w-36"
      value={recording} choices={[{ value: "on", label: "On" }, { value: "off", label: "Off" }]}
      onChange={onRecord} />
    {recording === "on" && <Field label="Record during Entry" path={["participants", "__entry__", "while_present", "record_audio"]} issues={issues}
      layout="inline" disabled={readOnly}>{control => <Checkbox {...control}
        checked={entryRecording}
        onCheckedChange={checked => onEntry(Boolean(checked))} />}</Field>}
    <SaveTranscriptsField value={transcript} path={path} issues={issues} disabled={readOnly} onSave={onTranscript} />
  </fieldset>;
}

function SaveTranscriptsField({ value, path, issues, disabled, onSave, inheritance = [] }: {
  value: string;
  path: string[];
  issues: InspectorProps["issues"];
  disabled?: boolean;
  onSave: (save: boolean | undefined) => void;
  inheritance?: { value: string; label: string }[];
}) {
  return <ChoiceField label="Save transcripts" path={[...path, "save_transcripts"]} issues={issues} disabled={disabled}
    layout="responsive-inline" labelClassName="sm:w-36"
    hint="Controls transcript storage. Speech recognition and live transcript routes have separate settings."
    value={value}
    choices={[...inheritance, { value: "allow", label: "Allow" }, { value: "deny", label: "Deny" }]}
    onChange={(next) => { if (!next) onSave(undefined); else onSave(next === "allow"); }} />;
}
