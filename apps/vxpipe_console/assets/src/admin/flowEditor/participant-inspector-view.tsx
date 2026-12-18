import { useState, type ReactNode } from "react";
import { Bot, Trash2, UserRound } from "lucide-react";
import { Button } from "../components/ui/button";
import { Dialog, DialogContent, DialogHeader, DialogTitle, DialogDescription, DialogFooter } from "../components/ui/dialog";

export function ParticipantInspectorView({ kind, name, readOnly, onDelete, renderSource, children }: {
  kind: "human" | "agent";
  name: string;
  readOnly: boolean;
  onDelete?: () => void;
  renderSource: (frame: { heading: ReactNode; actions: ReactNode; children: ReactNode }) => ReactNode;
  children: ReactNode;
}) {
  const [deleting, setDeleting] = useState(false);
  const Icon = kind === "agent" ? Bot : UserRound;
  return <aside className="flex h-full min-h-0 w-full flex-col overflow-hidden bg-background">
    {renderSource({
      heading: <><Icon className="h-3.5 w-3.5" /><span>{kind === "agent" ? "Agent" : "Human destination"}</span></>,
      actions: onDelete && <Button variant="outline" size="icon-sm" aria-label="Delete participant" disabled={readOnly}
        onClick={() => setDeleting(true)}><Trash2 className="h-4 w-4" /></Button>,
      children,
    })}
    <Dialog open={deleting && !!onDelete} onOpenChange={setDeleting}><DialogContent><DialogHeader>
      <DialogTitle>Delete {name}?</DialogTitle>
      <DialogDescription>{kind === "agent"
        ? "Remove this agent and its references from transfers, routes and overrides. If it handles the call, choose a new handler before saving."
        : "Remove this participant and its references from transfers, routes and overrides. If it handles incoming calls, choose a new handler before saving."}</DialogDescription>
    </DialogHeader><DialogFooter>
      <Button variant="outline" onClick={() => setDeleting(false)}>Cancel</Button>
      <Button variant="destructive" disabled={readOnly} onClick={() => { onDelete?.(); setDeleting(false); }}>Delete participant</Button>
    </DialogFooter></DialogContent></Dialog>
  </aside>;
}
