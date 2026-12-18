import { MemoryRouter } from "react-router";
import { IntegrationsDirectory } from "../integrations/IntegrationsDirectory";
import { SipCalls } from "./SipCalls";
import "../admin.css";

export default { title: "Vxpipe/Console/SIP examples", parameters: { layout: "fullscreen" } };
const tenant = { key: "tenant-a", name: "City Library", timezone: "UTC" };
const account = {
  id: "4a837799-754a-457e-b11a-4226f4a8f3d9",
  name: "Library",
  server: "pbx.example.test",
  port: 5061,
  username: "2001",
  extension: "2001",
  auth: null,
  version: 2,
  flows: 1,
  status: "registered",
};
const inventory = {
  tenant,
  installation_version: "0.1.0",
  directory_status: "local",
  connections: [],
  page: null,
  local_items: [],
  fallback_items: [],
  mcp_connections: [],
};
async function preview(url: RequestInfo | URL, init?: RequestInit) {
  if (init?.method === "POST" || init?.method === "PUT")
    return Response.json({ error: { code: "sip_server_not_allowed" } }, { status: 422 });
  return Response.json(
    String(url).includes("/sip-accounts")
      ? { accounts: [account] }
      : String(url).endsWith("categories")
        ? { categories: [] }
        : inventory,
  );
}
export function AccountDirectory() {
  return (
    <div className="vx-admin p-6" data-theme="dark">
      <MemoryRouter initialEntries={["/t/tenant-a/services"]}>
        <IntegrationsDirectory
          tenantKey="tenant-a"
          canManageMcps
          canEdit
          csrfToken="preview"
          fetchImpl={preview}
          onManage={() => {}}
        />
      </MemoryRouter>
    </div>
  );
}

export function CallDirectory() {
  return <SipCalls directory />;
}
