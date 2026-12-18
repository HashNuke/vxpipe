import { useMemo } from "react";
import { MemoryRouter } from "react-router";
import { IntegrationsApp } from "../../IntegrationsApp";
import { nextAccountId, type SampleAccount } from "./sampleAccounts";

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
      if (!init?.method || init.method === "GET") {
        return Response.json({ accounts: accounts.map(account => ({
          ...account, service: "asterisk_" + account.id, port: Number(account.port), status: "registered",
        })) });
      }
      if (!onSave) return Response.json({ error: { code: "sip_server_not_allowed" } }, { status: 422 });
      const id = url.slice(path.length + 1);
      const current = accounts.find(row => row.id === id);
      if (init.method === "DELETE") {
        onSave(accounts.filter(row => row.id !== id));
      } else {
        // Keep only display fields in the fixture, including after an edit.
        const { name, server, port, username, extension, auth } = JSON.parse(String(init.body));
        const updated: SampleAccount = {
          id: current?.id ?? nextAccountId(accounts), version: (current?.version ?? 0) + 1,
          flows: current?.flows ?? 0, name, server, port: String(port), username,
          extension: extension ?? "", auth: auth ?? "",
        };
        onSave(current ? accounts.map(row => row.id === id ? updated : row) : [updated, ...accounts]);
      }
      return Response.json({});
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
