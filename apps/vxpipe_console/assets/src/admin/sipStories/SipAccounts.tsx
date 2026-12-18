import { useMemo } from "react";
import { MemoryRouter } from "react-router";
import { IntegrationsApp } from "../../IntegrationsApp";
import { sampleAccountResponse, type SampleAccount } from "./sampleAccounts";

type Props = {
  tenantKey: string;
  accounts: SampleAccount[];
  onSave?: (rows: SampleAccount[]) => void;
};

function inventory({ tenantKey, accounts, onSave }: Props) {
  const tenant = { key: tenantKey, name: "City Library" };
  const path = `/api/tenants/${tenantKey}/sip-accounts`;
  return async (input: RequestInfo | URL, init?: RequestInit) => {
    const url = String(input);
    if (url === path || url.startsWith(path + "/")) {
      return sampleAccountResponse(url.slice(path.length + 1), accounts, init, onSave);
    }
    if (url.endsWith("categories")) return Response.json({ categories: [] });
    if (url.includes("/integrations?")) return Response.json({
      tenant, installation_version: "0.1.0", directory_status: "local", connections: [],
      page: null, local_items: [], fallback_items: [], mcp_connections: [],
    });
    return Response.json({}, { status: 503 });
  };
}

export function SipAccounts({ accounts, onSave, tenantKey }: Props) {
  const fetchImpl = useMemo(() => inventory({ tenantKey, accounts, onSave }), [tenantKey, accounts, onSave]);
  return (
    <MemoryRouter initialEntries={[`/t/${tenantKey}/services${onSave ? "/telephony" : ""}`]}>
      <IntegrationsApp scope={{ kind: "tenant", tenantKey, tenantName: "City Library" }}
        canManageMcps csrfToken="fixture" fetchImpl={fetchImpl} onNavigate={() => undefined} />
    </MemoryRouter>
  );
}
