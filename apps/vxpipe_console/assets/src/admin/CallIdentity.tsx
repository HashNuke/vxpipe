export function CallIdentity({
  callId,
  flowRevision,
}: {
  callId: string;
  flowRevision: number | null;
}) {
  return (
    <span
      className="block truncate font-mono text-xs text-[var(--admin-muted)]"
      title={callId}
    >
      {flowRevision !== null ? `v${flowRevision} · ` : null}
      <code>{callId}</code>
    </span>
  );
}
