import type { Playback } from "./RecordingPlayer";
import { useSyncExternalStore } from "react";
import type { CallDetailsReader } from "@vxpipe/core";
import { AlertTriangle } from "lucide-react";
import { CallRecording } from "./CallRecording";

export function CallArchiveStatus({ details, compact, tenantKey, callId, recordingHref, playbackHref, onPlayback }: {
  details: CallDetailsReader;
  compact?: boolean;
  tenantKey: string;
  callId: string;
  recordingHref?: string | null;
  playbackHref?: string;
  onPlayback?: (playback: Playback | null) => void;
}) {
  const snapshot = useSyncExternalStore(details.subscribe, details.getSnapshot, details.getSnapshot);
  const recording = snapshot.call.recording;
  const coverage = recording?.status === "recorded" ? recording.coverage : undefined;
  const base = `/api/tenants/${encodeURIComponent(tenantKey)}/calls/${encodeURIComponent(callId)}/recording`;
  const href = recordingHref === undefined ? `${base}.mka` : recordingHref;
  return (
    <>
      {!compact && coverage && (
        <span role="status" className="shrink-0 text-xs font-medium text-[var(--admin-ink)]">
          {coverage === "exclusions" ? "Recorded with exclusions" : "Incomplete recording"}
        </span>
      )}
      <CallRecording status={recording?.status ?? "not_requested"}
        playbackHref={playbackHref ?? `${base}.wav`} onPlayback={onPlayback} href={href} filename={`call-${callId}.mka`} />
      {!compact && snapshot.completeness.state === "incomplete" && <PartialHistory />}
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
