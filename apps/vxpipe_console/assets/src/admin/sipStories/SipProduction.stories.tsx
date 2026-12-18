import { StoryWorkspace } from "../stories/StoryWorkspace";
import { SipAccounts } from "./SipAccounts";
import { SipCalls } from "./SipCalls";
import "../admin.css";

export default { title: "Vxpipe/Console/SIP examples", parameters: { layout: "fullscreen" } };
const tenant = { key: "tenant-a", name: "City Library", timezone: "UTC" };
const account = {
  id: "4a837799-754a-457e-b11a-4226f4a8f3d9",
  name: "Library",
  server: "pbx.example.test",
  port: "5061",
  username: "2001",
  extension: "2001",
  version: 2,
  flows: 1,
};
export function AccountDirectory() {
  return (
    <StoryWorkspace tenant={tenant} path="/t/tenant-a/services">
      <SipAccounts accounts={[account]} tenantKey={tenant.key} />
    </StoryWorkspace>
  );
}

export function CallDirectory() {
  return <SipCalls directory />;
}
