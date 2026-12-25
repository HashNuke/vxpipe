import { Button } from "../components/ui/button";
import type { CapabilitySelection, EntryOpening as Opening } from "./types";
import type { ModelCatalog } from "../modelCatalog";
import { CapabilityFields } from "./capability-fields";
import { ChoiceField, TextField } from "./editor-fields";
import { editSource } from "./editSource";
import { ensureEntry, pruneEntry } from "./entry-settings";
import type { InspectorProps } from "./inspectorTypes";

type Props = InspectorProps & { catalog: ModelCatalog };

export function EntryOpening({ document, onChange, issues, catalog }: Props) {
  const { flowDefinition, readOnly } = document;
  const entry = flowDefinition.participants.__entry__;
  const opening = entry?.opening;


  function changeOpening(next: "none" | "text" | "file_url") {
    onChange(editSource(document, (draft) => {
      if (next === "none") {
        if (draft.participants.__entry__) {
          delete draft.participants.__entry__.opening;
          pruneEntry(draft);
        }
        return;
      }
      const target = ensureEntry(draft);
      target.opening = next === "text" ? { type: "text", text: "" } : { type: "file_url", url: "" };
    }));
  }

  function changeText(text: string) {
    onChange(editSource(document, (draft) => {
      const target = ensureEntry(draft);
      target.opening = { type: "text", text };
    }));
  }

  function changeUrl(url: string) {
    onChange(editSource(document, (draft) => {
      const target = ensureEntry(draft);
      target.opening = { type: "file_url", url };
    }));
  }

  function changeVoice(selection?: CapabilitySelection) {
    onChange(editSource(document, (draft) => {
      const target = ensureEntry(draft);
      if (selection === undefined) {
        if (target.capabilities) {
          delete target.capabilities.text_to_speech;
          if (!Object.keys(target.capabilities).length) delete target.capabilities;
        }
      } else {
        target.capabilities ??= {};
        target.capabilities.text_to_speech = structuredClone(selection);
      }
      pruneEntry(draft);
    }));
  }

  const callTts = flowDefinition.defaults?.capabilities?.text_to_speech;
  const override = entry?.capabilities?.text_to_speech;

  return <EntryOpeningView {...{ opening, readOnly, issues, catalog, override, callTts,
    changeOpening, changeText, changeUrl, changeVoice }} languages={flowDefinition.conversation_languages} />;
}

export function EntryOpeningView({ opening, readOnly, issues, catalog, override, callTts, languages,
  changeOpening, changeText, changeUrl, changeVoice }: {
  opening?: Opening;
  readOnly: boolean;
  issues?: InspectorProps["issues"];
  catalog: ModelCatalog;
  override?: CapabilitySelection;
  callTts?: CapabilitySelection;
  languages?: string[];
  changeOpening: (next: "none" | "text" | "file_url") => void;
  changeText: (text: string) => void;
  changeUrl: (url: string) => void;
  changeVoice: (selection?: CapabilitySelection) => void;
}) {
  const type = opening?.type ?? "none";
  return <section className="space-y-4 rounded-md border border-border/70 bg-muted/30 p-3" aria-label="Entry opening">
    <ChoiceField label="Opening" path={["participants", "__entry__", "opening"]} issues={issues} disabled={readOnly} value={type}
      choices={[{ value: "none", label: "None" }, { value: "text", label: "Text" }, { value: "file_url", label: "Audio file URL" }]}
      onChange={(next) => changeOpening(next as "none" | "text" | "file_url")} />
    {type === "text" && <>
      <TextField multiline label="Opening message" path={["participants", "__entry__", "opening", "text"]} issues={issues} disabled={readOnly}
        value={opening?.type === "text" ? opening.text : ""} onChange={changeText} />
      <div className="space-y-2">
        <h4 className="text-xs font-medium text-muted-foreground">Opening voice</h4>
        {override ? <Button type="button" size="sm" variant="outline" disabled={readOnly} onClick={() => changeVoice()}>
          Use call voice
        </Button> : callTts && <p className="text-xs text-muted-foreground">Using the call’s Text-to-Speech voice.</p>}
        <CapabilityFields conversationLanguages={languages} kind="text_to_speech"
          path={["participants", "__entry__", "capabilities", "text_to_speech"]}
          value={override ?? callTts} inherited={callTts} catalog={catalog} issues={issues} disabled={readOnly}
          onChange={changeVoice} />
      </div>
    </>}
    {type === "file_url" &&
      <TextField label="Audio file URL" path={["participants", "__entry__", "opening", "url"]} issues={issues} disabled={readOnly}
        value={opening?.type === "file_url" ? opening.url : ""} hint="Use an HTTPS URL." onChange={changeUrl} />}
  </section>;
}
