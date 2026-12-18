import { useState } from "react";
import { StoryWorkspace } from "../stories/StoryWorkspace";
import { EditorTheme } from "../flowEditor/EditorTheme";
import { SipAccounts } from "./SipAccounts";
import { SipFlow } from "./SipFlow";
import { SipCalls } from "./SipCalls";

import { initial } from "./sampleAccounts";

type Page = "incoming" | "integrations" | "calls";
const tenant = { key: "library", name: "City Library" };

export function SipReview({
  page,
  metrics = false,
  details = false,
  twilioConnected = false,
  telnyxEntry = false,
  connectedTransfer = false,
}: {
  page: Page;
  metrics?: boolean;
  details?: boolean;
  twilioConnected?: boolean;
  telnyxEntry?: boolean;
  connectedTransfer?: boolean;
}) {
  const [view, setView] = useState(page);
  const [accounts, setAccounts] = useState(initial);
  function navigateWorkspace(path: string) {
    if (path.endsWith("/calls")) setView("calls");
    else if (path.endsWith("/services")) setView("integrations");
    else if (path.endsWith("/flows")) setView("incoming");
    else return false;
    return true;
  }
  if (view === "calls") return <SipCalls details={details} qualityFirst={metrics} onWorkspaceNavigate={navigateWorkspace} />;
  if (view === "incoming") return (
    <EditorTheme>
      <SipFlow telnyxEntry={telnyxEntry} connectedTransfer={connectedTransfer}
        twilioConnected={twilioConnected} accounts={accounts} back={() => setView("integrations")} />
    </EditorTheme>
  );
  return (
    <StoryWorkspace tenant={tenant} path="/t/library/services" onWorkspaceNavigate={navigateWorkspace}>
      <SipAccounts accounts={accounts} tenantKey={tenant.key} onSave={setAccounts} />
    </StoryWorkspace>
  );
}
