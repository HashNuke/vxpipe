import type { Account } from "../integrations/SipAccountDialog";

export type SampleAccount = Account & { id: string; version: number; flows: number };

export const libraryId = "11111111-1234-4321-8000-000000000000";
export const initial: SampleAccount[] = [
  { id: libraryId, version: 1, flows: 1, name: "Library", server: "pbx.example.test", port: "5061", username: "library-desk", extension: "2001" },
  { id: "11111111-1234-4321-8000-000000000001", version: 1, flows: 0, name: "Reception", server: "pbx.example.test", port: "5061", username: "front-desk", extension: "2002" },
];

export function nextAccountId(accounts: SampleAccount[]) {
  let index = 2;
  while (accounts.some(row => row.id === id(index))) index++;
  return id(index);
}

function id(index: number) {
  return "11111111-1234-4321-8000-" + String(index).padStart(12, "0");
}

export function sampleAccountResponse(id: string, accounts: SampleAccount[], init?: RequestInit, onSave?: (rows: SampleAccount[]) => void) {
  if (!init?.method || init.method === "GET") {
    return Response.json({ accounts: accounts.map(account => ({
      ...account, service: "asterisk_" + account.id, port: Number(account.port), status: "registered",
    })) });
  }
  if (!onSave) return Response.json({ error: { code: "sip_server_not_allowed" } }, { status: 422 });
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
