import type { Playback } from "./RecordingPlayer";
import { useSyncExternalStore } from "react";
import type { CallDetailsReader } from "@vxpipe/core";
import { CallRecording } from "./CallRecording";

export function CallArchiveStatus({ details, tenantKey, callId, recordingHref, playbackHref, onPlayback }: {
  details: CallDetailsReader;
  tenantKey: string;
  callId: string;
  recordingHref?: string | null;
  playbackHref?: string;
  onPlayback?: (playback: Playback | null) => void;
}) {
  const snapshot = useSyncExternalStore(details.subscribe, details.getSnapshot, details.getSnapshot);
  const recording = snapshot.call.recording;
  const base = `/api/tenants/${encodeURIComponent(tenantKey)}/calls/${encodeURIComponent(callId)}/recording`;
  const href = recordingHref === undefined ? `${base}.mka` : recordingHref;
  return (
    <CallRecording
      status={recording?.status ?? "not_requested"}
      playbackHref={playbackHref ?? `${base}.wav`}
      onPlayback={onPlayback}
      href={href}
      filename={`call-${callId}.mka`}
    />
  );
}
