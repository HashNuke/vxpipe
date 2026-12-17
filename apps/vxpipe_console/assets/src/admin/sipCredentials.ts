export type SipLogin = { id: string; username: string | null; flows: number };
export type SipChoice = { id: string; username: string; service: string };
export type SipChange = { id?: string; username: string; password: string } | { id: string; remove: true };

export const sipId = (id: unknown): id is string =>
  typeof id === "string" && /^[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}$/.test(id);

export function sipIdentity(value: unknown): boolean {
  return typeof value === "object" && value !== null && "id" in value && sipId(value.id)
    && "username" in value && typeof value.username === "string" && /^[a-zA-Z0-9]{4,32}$/.test(value.username);
}

export function isAsteriskService(service: unknown) {
  return typeof service === "string" && service.startsWith("asterisk_") && sipId(service.slice("asterisk_".length));
}
