import { useSyncExternalStore } from "react";
import type { CallDetailsReader } from "@vxpipe/core";
import { AlertTriangle } from "lucide-react";
import { CallRecording } from "./CallRecording";

export function CallArchiveStatus({ details, tenantKey, callId, recordingHref }: {
  details: CallDetailsReader;
  tenantKey: string;
  callId: string;
  recordingHref?: string;
}) {
  const snapshot = useSyncExternalStore(details.subscribe, details.getSnapshot, details.getSnapshot);
  const href = recordingHref ?? `/api/tenants/${encodeURIComponent(tenantKey)}/calls/${encodeURIComponent(callId)}/recording.mka`;
  return (
    <>
      <CallRecording status={snapshot.call.recording?.status ?? "not_requested"}
        href={href} filename={`call-${callId}.mka`} />
      {snapshot.completeness.state === "incomplete" && <PartialHistory />}
    </>
  );
}

function PartialHistory() {
  return <span
    className="inline-flex shrink-0 items-center gap-1 text-[var(--admin-amber)]"
    role="status"
    title="This call history may be incomplete."
  >
    <AlertTriangle aria-hidden="true" className="size-3" />
    Partial history
  </span>;
}
