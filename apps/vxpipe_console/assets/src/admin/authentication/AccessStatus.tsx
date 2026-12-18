import { PageNotice } from "../PageNotice";

export function AccessStatus({ unavailable, statusLabel, unavailableTitle, unavailableMessage }: {
  unavailable: boolean;
  statusLabel: string;
  unavailableTitle: string;
  unavailableMessage: string;
}) {
  return unavailable ? (
    <main className="access-page">
      <PageNotice kind="unavailable" title={unavailableTitle} message={unavailableMessage} />
    </main>
  ) : (
    <main className="access-page" role="status">{statusLabel}</main>
  );
}
