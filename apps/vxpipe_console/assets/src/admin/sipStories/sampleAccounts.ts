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
