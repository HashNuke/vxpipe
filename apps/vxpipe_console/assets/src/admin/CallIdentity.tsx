import { CopyButton } from "./CopyButton";

export function CallIdentity({
  callId,
  flowRevision,
}: {
  callId: string;
  flowRevision: number | null;
}) {
  return (
    <div className="flex items-center gap-2 has-[[role=alert]]:basis-full has-[[role=alert]]:break-all font-mono text-xs text-[var(--admin-muted)]">
      {flowRevision !== null ? <span className="shrink-0 whitespace-nowrap" title="Published version">v{flowRevision}</span> : null}
      <CopyButton
        compact
        value={callId}
        label={callId.length > 6 ? `…${callId.slice(-6)}` : callId}
        aria-label="Copy call ID"
        errorMessage={`Copy failed. Copy manually: ${callId}`}
      />
    </div>
  );
}
