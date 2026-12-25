import { useState, useSyncExternalStore, type MouseEventHandler, type ReactNode } from "react";
import { InspectorViewport, narrowViewport } from "./inspector-viewport";
import { FlowEditorHeader, type EditorHeaderProps } from "./editor-header";
import { FlowEditorToolbar } from "./editor-toolbar";
import { FlowCanvas, type FlowCanvasProps } from "./flow-canvas";
import { Sheet, SheetContent, SheetHeader, SheetTitle, SheetDescription } from "../components/ui/sheet";

function subscribeViewport(callback: () => void) {
  window.addEventListener("resize", callback);
  return () => window.removeEventListener("resize", callback);
}
const serverViewport = () => false;

export type LatestRevisionLink = { href: string; onClick?: MouseEventHandler<HTMLAnchorElement> };

type Props = FlowCanvasProps & Omit<EditorHeaderProps, "flowName" | "readOnly"> & {
  inspector: ReactNode;
  latestRevision?: LatestRevisionLink;
  inspectorTitle: string;
  inspectorRequest?: number;
  onAddNode: (kind: "agent" | "human") => void;
};

/** Canvas/sidebar geometry copied from Callpipe, with a standard Sheet on phones. */
export function FlowEditorLayout({ document, selectedNodeId, issues, onConnect, onSelectNode, onSelectEdge, inspector, inspectorTitle, inspectorRequest, onAddNode, latestRevision, ...header }: Props) {
  return <FlowEditorLayoutView {...{ inspector, inspectorTitle, inspectorRequest, latestRevision, onSelectNode, onSelectEdge }}
    loading={header.loading} notice={document.notice}
    renderCanvas={({ arrangement, onSelectNode, onSelectEdge }) =>
      <FlowCanvas key={arrangement} {...{ document, selectedNodeId, issues, onConnect, onSelectNode, onSelectEdge }} />}
    renderHeader={({ arrange, openSettings }) =>
      <FlowEditorHeader {...header} flowName={document.flowDefinition.name} readOnly={document.readOnly}
        toolbar={<FlowEditorToolbar onAddNode={onAddNode} onArrangeNodes={arrange} onOpenCallSettings={openSettings}
          settingsIssues={issues?.$settings ?? 0} readOnly={document.readOnly || header.loading || header.saving || header.publishing} />} />} />;
}

type SelectionActions = Pick<FlowCanvasProps, "onSelectNode" | "onSelectEdge">;

export function FlowEditorLayoutView({ inspector, inspectorTitle, inspectorRequest, latestRevision, onSelectNode,
  onSelectEdge, loading, notice, renderCanvas, renderHeader }:
  Pick<Props, "inspector" | "inspectorTitle" | "inspectorRequest" | "latestRevision" | "loading"> & SelectionActions & {
    notice?: string;
    renderCanvas: (controls: SelectionActions & { arrangement: number }) => ReactNode;
    renderHeader: (controls: { arrange: () => void; openSettings: () => void }) => ReactNode;
  }) {
  const [arrangement, setArrangement] = useState(0);
  const [inspectorOpen, setInspectorOpen] = useState(false);
  const [dismissedRequest, setDismissedRequest] = useState<number>();
  const requested = inspectorRequest !== undefined && inspectorRequest !== dismissedRequest;
  const [pinnedViewport, setPinnedViewport] = useState<boolean>();
  const viewport = useSyncExternalStore(subscribeViewport, narrowViewport, serverViewport);
  const narrow = pinnedViewport ?? viewport;
  const panel = <InspectorViewport value={setPinnedViewport}>{inspector}</InspectorViewport>;
  function selectNode(id: string | null) { onSelectNode(id); if (narrow) setInspectorOpen(true); }
  function selectEdge(id: string) { onSelectEdge(id); if (narrow) setInspectorOpen(true); }
  return (
    <main className="relative h-dvh min-h-0 overflow-hidden overscroll-none bg-muted">
      {loading && <div role="status" className="absolute inset-0 z-20 grid place-items-center bg-background/80 text-sm font-medium text-muted-foreground">Loading flow…</div>}
      {renderCanvas({ arrangement, onSelectNode: selectNode, onSelectEdge: selectEdge })}
      {renderHeader({ arrange: () => setArrangement(value => value + 1), openSettings: () => selectNode(null) })}
      {notice && <p role="status" className="absolute left-4 right-4 top-44 z-10 rounded-md border bg-background p-3 text-sm lg:right-[35rem]">{notice}{latestRevision && <span className="mt-2 block"><a className="underline" href={latestRevision.href} onClick={latestRevision.onClick}>Continue editing latest revision</a></span>}</p>}
      {!narrow && <section aria-label={inspectorTitle} data-flow-editor-sidebar className="absolute inset-y-0 right-0 z-10 flex w-[34rem] max-w-full min-h-0 flex-col overflow-auto border-l border-border bg-background/95 shadow-xl backdrop-blur">{panel}</section>}
      {narrow && <Sheet open={inspectorOpen || requested} onOpenChange={(open) => { setInspectorOpen(open); if (!open) setDismissedRequest(inspectorRequest); }}><SheetContent className="w-full gap-0 overflow-y-auto pt-10 sm:max-w-[34rem]">
        <SheetHeader className="sr-only"><SheetTitle>{inspectorTitle}</SheetTitle><SheetDescription className="sr-only">Edit the selected flow settings.</SheetDescription></SheetHeader>
        {panel}
      </SheetContent></Sheet>}
    </main>
  );
}
