import type { ModelCatalog } from "../modelCatalog";
import type { CallSpecSource, CapabilitySelection, SourceIssue } from "./types";

export function voiceSelectionIssues(source: CallSpecSource, catalog: ModelCatalog): SourceIssue[] {
  const issues: SourceIssue[] = [];
  function check(selection: CapabilitySelection | undefined, path: string[]) {
    const providers = catalog.text_to_speech;
    if (typeof selection?.provider !== "string" || !providers || !Object.hasOwn(providers, selection.provider)) return;
    const model = providers[selection.provider]?.find(model => model.id === selection.model);
    if (!model?.voices) return;
    const parameter = model.voices.parameter;
    const voice = selection.options?.[parameter];
    if (typeof voice !== "string" || !voice.trim()) {
      issues.push({ code: "tts_voice_required", path: [...path, "options", parameter],
        reason: "Choose a voice before saving or publishing." });
    }
  }
  check(source.defaults?.capabilities?.text_to_speech, ["defaults", "capabilities", "text_to_speech"]);
  for (const [key, participant] of Object.entries(source.participants ?? {})) {
    check(participant?.capabilities?.text_to_speech, ["participants", key, "capabilities", "text_to_speech"]);
  }
  if (source.opening_audio?.type === "text") check(source.opening_audio.text_to_speech, ["opening_audio", "text_to_speech"]);
  return issues;
}
