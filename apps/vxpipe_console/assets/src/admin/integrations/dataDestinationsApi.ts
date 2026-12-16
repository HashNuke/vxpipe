import type { IntegrationFetch } from "./useInventory";

export type Field = { section: string; name: string };
export type Scope = Record<string, string[]>;
export type Destination = { id: string; url: string; fields: Scope };
export type Credentials = { signing_key: string; callback_token: string };
export type Operation = "rotate" | "retire-previous" | "disable";
export type Change = { action: "create"; url: string; fields: Scope } | { action: Operation; destination: Destination };
export type Access = { tenant: string; csrf: string; fetchImpl: IntegrationFetch; expired: () => void };

export function fieldsFor(rows: Field[]): Scope | null {
  const values = new Map<string, Set<string>>();
  for (const {section, name} of rows) {
    if (!/^[a-zA-Z0-9_-]{1,128}$/.test(section) || !name.trim() || name.includes("\0") || new TextEncoder().encode(name).length > 4096) return null;
    const names = values.get(section) ?? new Set<string>();
    if (names.has(name)) return null;
    values.set(section, names.add(name));
  }
  return values.size ? Object.fromEntries([...values].map(([key, names]) => [key, [...names]])) : null;
}

export function endpoint(value: string) {
  try {
    const url = new URL(value);
    return /^https:\/\//i.test(value) && !url.username && !url.password && !value.includes("#") &&
      !/[\s\\]/.test(value) && new TextEncoder().encode(value).length <= 2048;
  } catch { return false; }
}

const object = (value: unknown): value is Record<string, unknown> => !!value && typeof value === "object" && !Array.isArray(value);
function destination(value: unknown): value is Destination {
  return object(value) && typeof value.id === "string" && /^[a-f0-9]{8}-(?:[a-f0-9]{4}-){3}[a-f0-9]{12}$/i.test(value.id) &&
    typeof value.url === "string" && object(value.fields) && Object.values(value.fields).every(names =>
      Array.isArray(names) && names.every(name => typeof name === "string"));
}

export class DestinationError extends Error {}

async function request(access: Access, suffix: string, method: string, signal: AbortSignal, body?: unknown) {
  const base = "/api/tenants/" + encodeURIComponent(access.tenant) + "/data-destinations";
  const response = await access.fetchImpl(base + suffix, {
    method, signal, credentials: "same-origin", cache: "no-store", redirect: "error",
    headers: { accept: "application/json", ...(body === undefined ? {} : { "content-type": "application/json", "x-csrf-token": access.csrf }) },
    ...(body === undefined ? {} : { body: JSON.stringify(body) }),
  });
  if (signal.aborted) throw new Error();
  if (response.status === 401) access.expired();
  if (response.status === 403) throw new DestinationError("You need permission to manage integrations for this tenant.");
  if (response.status === 404) throw new DestinationError("This destination is no longer available. Reopen the list to refresh it.");
  if (response.status === 409) throw new DestinationError("This URL is already approved. Manage its existing destination instead.");
  if (response.status === 422) throw new DestinationError("Check the HTTPS URL and the section and field names.");
  if (!response.ok) throw new Error();
  return response;
}

export async function listDestinations(access: Access, signal: AbortSignal) {
  const response = await request(access, "", "GET", signal);
  const data: unknown = await response.json();
  if (!object(data) || !Array.isArray(data.destinations) || !data.destinations.every(destination)) throw new Error();
  return data.destinations;
}

export async function applyChange(access: Access, change: Change, signal: AbortSignal): Promise<Credentials | null> {
  const action = change.action;
  const suffix = action === "create" ? "" : "/" + encodeURIComponent(change.destination.id) + (action === "disable" ? "" : "/" + action);
  const body = action === "create" ? { url: change.url, fields: change.fields } : {};
  const response = await request(access, suffix, action === "disable" ? "DELETE" : "POST", signal, body);
  if (action === "disable" || action === "retire-previous") {
    if (response.status !== 204) throw new Error();
    return null;
  }
  const data: unknown = await response.json();
  if (!object(data) || typeof data.signing_key !== "string" || !data.signing_key.startsWith("whsec_") ||
      typeof data.callback_token !== "string" || !data.callback_token.startsWith("vxd_")) throw new Error();
  return { signing_key: data.signing_key, callback_token: data.callback_token };
}
