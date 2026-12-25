import { stringifySourceJson } from "./source-json";
import { useRef } from "react";
import { Download } from "lucide-react";
import { Button } from "../Button";
import { CopyButton } from "../CopyButton";
import { Sheet, SheetContent, SheetDescription, SheetHeader, SheetTitle } from "../components/ui/sheet";
import { JsonEditor } from "./json-editor";
import { useJsonDrafts } from "./json-drafts";
import { useApplyJson } from "./json-catalog";
import type { ModelCatalog } from "../modelCatalog";
import type { ActionFeedback } from "./errorPresentation";
import type { FlowDefinition, SourceDocument } from "./types";
export function SourceView({ open, onOpenChange, flowDefinition, catalog = {}, onFeedback, onChange, readOnly = !onChange }: { open: boolean; onOpenChange: (open: boolean) => void; flowDefinition: FlowDefinition; catalog?: ModelCatalog; onChange?: (document: SourceDocument) => void; readOnly?: boolean; onFeedback: (feedback: ActionFeedback) => void }) {
  const text = stringifySourceJson(flowDefinition, 2)!;
  const { drafts, setDraft } = useJsonDrafts();
  const apply = useApplyJson({ flowDefinition, readOnly }, catalog, onChange, open);
  const exportText = drafts.flow?.text ?? text;
  function download() {
    let url: string | undefined;
    try {
      url = URL.createObjectURL(new Blob([exportText], { type: "application/json" }));
      const link = document.createElement("a"); link.href = url; link.download = "flow.json"; link.click();
    } catch { onFeedback({ tone: "error", persistent: true, message: "Couldn't download JSON. Try copying it instead." }); }
    finally { if (url) URL.revokeObjectURL(url); }
  }
  return <FlowSourceSheet {...{ open, onOpenChange, readOnly, exportText, download }}
    editor={<JsonEditor label="Flow JSON" value={text} readOnly={readOnly} draft={drafts.flow} onDraftChange={(draft) => setDraft("flow", draft)} onApply={apply} />} />;
}

export function FlowSourceSheet({ open, onOpenChange, readOnly, exportText, download, editor }: {
  open: boolean;
  onOpenChange: (open: boolean) => void;
  readOnly: boolean;
  exportText: string;
  download: () => void;
  editor: React.ReactNode;
}) {
  const opener = useRef<HTMLElement | null>(null);
  return <Sheet modal={false} open={open} onOpenChange={onOpenChange}><SheetContent className="w-full sm:max-w-2xl" onOpenAutoFocus={() => { opener.current = document.activeElement instanceof HTMLElement ? document.activeElement : null; }} onCloseAutoFocus={(event) => { event.preventDefault(); opener.current?.focus(); }}>
    <SheetHeader><SheetTitle>Flow source</SheetTitle><SheetDescription>{readOnly ? "Read-only JSON for the current flow, including unsaved edits." : "Edit the entire flow, including model and provider options."}</SheetDescription></SheetHeader>
    <div className="flex flex-wrap gap-2 px-4"><CopyButton value={exportText} label="Copy JSON" errorMessage="Copy failed. Select the JSON and copy it manually." /><Button type="button" onClick={download}><Download className="h-4 w-4" />Download JSON</Button></div>
    <div className="flex min-h-0 flex-1 flex-col p-4 pt-0">{editor}</div>
  </SheetContent></Sheet>;
}
