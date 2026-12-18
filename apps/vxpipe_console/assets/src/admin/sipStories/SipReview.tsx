import { useState } from "react";
import { StoryWorkspace } from "../stories/StoryWorkspace";
import { EditorTheme } from "../flowEditor/EditorTheme";
import { SipAccounts } from "./SipAccounts";
import { SipFlow } from "./SipFlow";
import { SipCalls } from "./SipCalls";

export type Account = {
  name: string;
  server: string;
  port: string;
  username: string;
  extension: string;
  auth?: string;
};
type Page = "incoming" | "integrations" | "calls";
const initial: Account[] = [
  { name: "Library", server: "pbx.example.test", port: "5061", username: "library-desk", extension: "2001" },
  { name: "Reception", server: "pbx.example.test", port: "5061", username: "front-desk", extension: "2002" },
];
const tenant = { key: "library", name: "City Library" };

export function SipReview({
  page,
  open = false,
  metrics = false,
  details = false,
  twilioConnected = false,
  telnyxEntry = false,
  connectedTransfer = false,
}: {
  page: Page;
  open?: boolean;
  metrics?: boolean;
  details?: boolean;
  twilioConnected?: boolean;
  telnyxEntry?: boolean;
  connectedTransfer?: boolean;
}) {
  const [view, setView] = useState(page);
  const [accounts, setAccounts] = useState(initial);
  const [showDialog, setShowDialog] = useState(open);
  function go(next: Page) {
    setShowDialog(false);
    setView(next);
  }
  function navigateWorkspace(path: string) {
    if (path.endsWith("/calls")) go("calls");
    else if (path.endsWith("/services")) go("integrations");
    else if (path.endsWith("/flows")) go("incoming");
    else return false;
    return true;
  }
  if (view === "calls") return <SipCalls details={details} qualityFirst={metrics} onWorkspaceNavigate={navigateWorkspace} />;
  return (
    <EditorTheme>
      {view === "incoming" ? (
        <SipFlow
          telnyxEntry={telnyxEntry}
          connectedTransfer={connectedTransfer}
          twilioConnected={twilioConnected}
          key={view}
          accounts={accounts}
          back={() => go("integrations")}
        />
      ) : (
        <StoryWorkspace
          key={view}
          tenant={tenant}
          path="/t/library/services"
          onWorkspaceNavigate={navigateWorkspace}
        >
          <SipAccounts accounts={accounts} open={showDialog} onSave={setAccounts} />
        </StoryWorkspace>
      )}
    </EditorTheme>
  );
}
