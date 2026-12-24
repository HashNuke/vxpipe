import { useMemo } from "react";
import type { CallDetailsReader, CallDetailsSnapshot } from "@vxpipe/core";
import { CallConsole, type CallConsoleProps } from "@vxpipe/react";
import { useInspectionRefresh } from "./useInspectionRefresh";

function quietReader(reader: CallDetailsReader): CallDetailsReader {
  let previous: CallDetailsSnapshot;
  let quiet: CallDetailsSnapshot;
  return {
    subscribe: reader.subscribe,
    getSnapshot() {
      const current = reader.getSnapshot();
      if (current !== previous) {
        previous = current;
        quiet = { ...current, participants: current.participants.map(person =>
          person.value.state === "speaking"
            ? { ...person, value: { ...person.value, state: "listening" } }
            : person) };
      }
      return quiet;
    },
  };
}

export function InspectionConsole({ tenantKey, reconnecting, ...props }: CallConsoleProps & {
  tenantKey?: string;
  reconnecting?: boolean;
}) {
  const state = useInspectionRefresh(props.controller, tenantKey);
  const stale = reconnecting || state.reconnecting;
  const { details } = props.controller;
  const quiet = useMemo(() => quietReader(details), [details]);
  if (state.retry) return <InspectionUnavailable onRetry={state.retry} />;
  return <CallConsole {...props} inspectConversation
    controller={stale ? { ...props.controller, details: quiet } : props.controller}
    headerContext={<>
      {stale && <span role="status" className="text-xs text-[var(--admin-amber)]">Reconnecting · Checking every 10 seconds</span>}
      {props.headerContext}
    </>} />;
}

function InspectionUnavailable({ onRetry }: { onRetry: () => void }) {
  return <div className="vx-inspection-state vx-inspection-error" role="alert">
    <p>Call inspection is unavailable.</p>
    <button type="button" onClick={onRetry}>Retry</button>
  </div>;
}
