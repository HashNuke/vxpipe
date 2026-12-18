import type { CallRecordingStatus } from "@vxpipe/core";

export function CallRecording({ status, href, filename }: {
  status: CallRecordingStatus["status"];
  href: string;
  filename: string;
}) {
  if (status === "recorded") {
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
