import { InspectorShell } from "./inspector-primitives";

/** The copied generic inspector covers stale selections; all supported kinds have editors. */
export function GenericNodeInspector({ participantKey }: { participantKey: string }) {
  return <InspectorShell title={participantKey} subtitle="Agent unavailable">
    <p className="text-sm text-muted-foreground">This agent is no longer in the flow. Select another agent or Call settings.</p>
  </InspectorShell>;
}
