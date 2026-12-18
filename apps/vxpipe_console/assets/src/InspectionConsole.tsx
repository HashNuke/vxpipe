import { CallConsole, type CallConsoleProps } from "@vxpipe/react";
import { useInspectionRefresh } from "./useInspectionRefresh";

export function InspectionConsole(props: CallConsoleProps) {
  const retry = useInspectionRefresh(props.controller);
  return retry ? <InspectionUnavailable onRetry={retry} /> : <CallConsole {...props} inspectConversation />;
}

function InspectionUnavailable({ onRetry }: { onRetry: () => void }) {
  return <div className="vx-inspection-state vx-inspection-error" role="alert">
    <p>Call inspection is unavailable.</p>
    <button type="button" onClick={onRetry}>Retry</button>
  </div>;
}
