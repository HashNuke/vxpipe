import { PageNotice } from "../PageNotice";

export function AccessDenied() {
  return (
    <main className="access-page">
      <PageNotice
        kind="unavailable"
        title="Access unavailable"
        message="Your role does not allow this action."
      />
    </main>
  );
}
