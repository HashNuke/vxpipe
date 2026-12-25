import { useState } from "react";
import { Button } from "../components/ui/button";
import { Dialog, DialogContent, DialogDescription, DialogFooter, DialogHeader, DialogTitle } from "../components/ui/dialog";
import { useActionFailure } from "./action-failure-context";
import { ChoiceField } from "./editor-fields";
import { agent } from "./edits";
import { IssueAnchor } from "./issue-anchor";
import { setTool } from "./tool-edits";
import { integrationLabel, type InspectorProps, type ToolCatalog } from "./inspectorTypes";

export function EditToolModal({ document, onChange, issues, participantKey, name, catalog, onClose }: InspectorProps & { participantKey: string; name: string; catalog?: ToolCatalog; onClose: () => void }) {
  const saved = agent(document.flowDefinition, participantKey).tools?.[name];
  const [mode, setMode] = useState(saved?.conversation_mode ?? "blocking");
  const [error, setError] = useState("");
  const reportFailure = useActionFailure();
  const path = ["participants", participantKey, "tools", name];
  function submit() {
    try {
      if (!saved) throw new Error("That tool no longer exists.");
      const selection = { ...saved };
      if (mode !== (saved.conversation_mode ?? "blocking")) {
        if (mode === "blocking") delete selection.conversation_mode;
        else selection.conversation_mode = mode;
      }
      onChange(setTool(document, participantKey, name, name, selection));
      onClose();
    } catch (error) {
      setError(error instanceof Error ? error.message : "This tool could not be saved.");
      reportFailure("Couldn't save this tool. Your changes are still here.");
    }
  }
  const description = saved?.type === "mcp" ? `${catalog && saved.integration ? integrationLabel(catalog, saved.integration) : saved.integration} · ${saved.tool}` : saved?.tool ?? name;
  return <EditToolModalView {...{ description, path, issues, mode, error, submit, onClose }}
    readOnly={document.readOnly} canSave={!document.readOnly && !!saved} onMode={setMode} />;
}

export function EditToolModalView({ description, path, issues, mode, error, submit, onClose, readOnly, canSave, onMode }: {
  description: string;
  path: string[];
  issues?: InspectorProps["issues"];
  mode: string;
  error?: string;
  submit: () => void;
  onClose: () => void;
  readOnly: boolean;
  canSave: boolean;
  onMode: (mode: "blocking" | "non_blocking") => void;
}) {
  return <Dialog open onOpenChange={(open) => { if (!open) onClose(); }}><DialogContent>
    <DialogHeader className="text-left"><DialogTitle>Edit tool</DialogTitle><DialogDescription className="wrap-anywhere">{description}</DialogDescription></DialogHeader>
    <IssueAnchor path={path} issues={issues}>
      <ChoiceField label="Conversation mode" path={[...path, "conversation_mode"]} issues={issues} disabled={readOnly} value={mode}
        choices={[{ value: "blocking", label: "Blocking" }, { value: "non_blocking", label: "Non-blocking" }]} onChange={(value) => onMode(value === "non_blocking" ? "non_blocking" : "blocking")}
        hint="Blocking waits for the result. Non-blocking lets the conversation continue while the tool runs." />
    </IssueAnchor>
    {error && <p role="alert" className="text-sm text-destructive">{error}</p>}
    <DialogFooter className="flex-row justify-end"><Button variant="outline" onClick={onClose}>Cancel</Button><Button disabled={!canSave} onClick={submit}>Save tool</Button></DialogFooter>
  </DialogContent></Dialog>;
}
