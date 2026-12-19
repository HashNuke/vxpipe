import { Download } from "lucide-react";
import { RecordingPlayer, type Playback } from "./RecordingPlayer";
import type { CallRecordingStatus } from "@vxpipe/core";

export function CallRecording({ status, href, playbackHref, filename, onPlayback }: {
  status: CallRecordingStatus["status"];
  href: string | null;
  playbackHref?: string;
  onPlayback?: (playback: Playback | null) => void;
  filename: string;
}) {
  if (status === "recorded") {
    const disabledDownload = (
      <button
        type="button"
        disabled
        aria-label="Download recording"
        title="Download unavailable"
        className="grid size-8 shrink-0 cursor-not-allowed place-items-center text-[var(--admin-muted)] opacity-45"
      >
        <Download className="size-4" aria-hidden="true" />
      </button>
    );
    if (playbackHref) {
      return (
        <div className="flex w-full min-w-0 flex-wrap items-center gap-1 p-1 text-[var(--admin-muted)]">
          <RecordingPlayer key={playbackHref} src={playbackHref} onPlayback={onPlayback}>
            {href ? (
              <a
                aria-label="Download recording"
                title="Download recording"
                className="grid size-8 shrink-0 place-items-center rounded-l-md only:rounded-r-md text-[var(--admin-ink)] hover:bg-[var(--admin-soft)]"
                download={filename}
                href={href}
              >
                <Download className="size-4" aria-hidden="true" />
              </a>
            ) : disabledDownload}
          </RecordingPlayer>
        </div>
      );
    }
    if (!href) return disabledDownload;
    return (
      <a
        className="shrink-0 text-xs font-medium text-[var(--admin-ink)] underline underline-offset-2 hover:no-underline"
        download={filename}
        href={href}
      >
        Download recording
      </a>
    );
  }

  if (status === "unavailable") {
    return (
      <span className="shrink-0 text-xs text-[var(--admin-muted)]">
        Recording unavailable
      </span>
    );
  }

  return (
    <span className="shrink-0 text-xs text-[var(--admin-muted)]">Not recorded</span>
  );
}
