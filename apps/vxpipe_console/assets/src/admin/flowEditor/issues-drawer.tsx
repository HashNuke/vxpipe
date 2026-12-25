import { useRef } from "react";
import { Button } from "../components/ui/button";
import { Sheet, SheetContent, SheetDescription, SheetHeader, SheetTitle } from "../components/ui/sheet";
import { locateIssue } from "./errorPresentation";
import type { FlowDefinition, SourceIssue } from "./types";
export function IssuesDrawer({ open, onOpenChange, flowDefinition, issues, onShow }: { open: boolean; onOpenChange: (open: boolean) => void; flowDefinition: FlowDefinition; issues: SourceIssue[]; onShow: (issue: SourceIssue) => void }) {
  const showing = useRef(false);
  const opener = useRef<HTMLElement | null>(null);
  return <Sheet open={open} onOpenChange={onOpenChange}><SheetContent className="w-full overflow-auto sm:max-w-lg" onOpenAutoFocus={() => { opener.current = document.activeElement instanceof HTMLElement ? document.activeElement : null; }} onCloseAutoFocus={(event) => { event.preventDefault(); if (!showing.current) opener.current?.focus(); showing.current = false; }}>
    <SheetHeader><SheetTitle>Flow issues</SheetTitle><SheetDescription>Choose Show to open the relevant settings.</SheetDescription></SheetHeader>
    <div className="space-y-3 px-4 pb-4">{issues.map((issue, index) => {
      const location = locateIssue(flowDefinition, issue.path);
      const label = location?.label;
      return <section key={index} className="space-y-2 rounded-md border p-3">
      <h3 className="wrap-anywhere text-sm font-medium">{label ?? "Flow"}</h3>
      <p className="wrap-anywhere text-sm text-muted-foreground">{issue.reason}</p>
      <Button variant="outline" size="sm" onClick={() => { showing.current = location !== null; onShow(issue); }} className="h-auto max-w-full whitespace-normal wrap-anywhere">{issue.path[2] === "guardrails" && label ? `Show ${label}` : "Show"}</Button>
    </section>; })}{!issues.length && <p className="text-sm text-muted-foreground">No issues found.</p>}</div>
  </SheetContent></Sheet>;
}
