import type { EditorFetch } from "./editor-api";
import { record } from "./validationFields";

export type Webhook = { id: string; url: string };
export type Credentials = { signing_key: string; callback_token: string };
export type WebhookAction = "create" | "rotate" | "retire-previous" | "disable";
export type WebhookClient = ReturnType<typeof createWebhookClient>;
export class WebhookError extends Error {}

export function validWebhookUrl(value: string) {
  try {
    const url = new URL(value);
    const authority = /^https:\/\/([^/?#]+)/i.exec(value)?.[1];
    return !!authority && !authority.includes("@") && url.port !== "0" && !value.includes("#") &&
      !/[\s\\]/.test(value) && new TextEncoder().encode(value).length <= 2048;
  } catch { return false; }
}

const validId = (id: unknown): id is string =>
  typeof id === "string" && /^[a-f0-9]{8}-(?:[a-f0-9]{4}-){3}[a-f0-9]{12}$/i.test(id);

export function isWebhook(value: unknown): value is Webhook {
  return record(value) && typeof value.url === "string" && validId(value.id);
}

// Keep only URL and ID for the lifetime of this tenant's editor. Credentials
// go directly to the one-time view and never enter the flow or its undo history.
export function createWebhookClient(tenant: string, csrf: string, fetch: EditorFetch, initial: Webhook[]) {
  const ids = new Map(initial.map(item => [item.url, item.id]));
  const base = "/api/tenants/" + encodeURIComponent(tenant) + "/data-destinations";
  async function change(action: WebhookAction, url: string, signal: AbortSignal): Promise<Credentials | null> {
    const id = ids.get(url);
    if (!validWebhookUrl(url) || !csrf || (action === "create" ? id : !id)) throw new Error();
    const suffix = action === "create" ? "" : "/" + id + (action === "disable" ? "" : "/" + action);
    const response = await fetch(base + suffix, {
      method: action === "disable" ? "DELETE" : "POST", signal, credentials: "same-origin", cache: "no-store", redirect: "error",
      headers: { accept: "application/json", "content-type": "application/json", "x-csrf-token": csrf },
      body: JSON.stringify(action === "create" ? { url } : {}),
    });
    if (signal.aborted) throw new Error();
    if (response.status === 401) throw new WebhookError("Sign in again before saving this webhook.");
    if (response.status === 403) throw new WebhookError("You need permission to manage this tenant’s services to set up webhook credentials.");
    if (response.status === 404 || response.status === 409) throw new WebhookError("This webhook changed in another session. Reload the editor to refresh its credentials.");
    if (response.status === 422) throw new WebhookError("Enter an HTTPS webhook URL without credentials or a fragment.");
    if (action === "disable" || action === "retire-previous") {
      if (response.status !== 204) throw new Error();
      if (action === "disable") ids.delete(url);
      return null;
    }
    if (response.status !== (action === "create" ? 201 : 200)) throw new Error();
    const data: unknown = await response.json();
    if (signal.aborted || !record(data) || !validId(data.id) || (id && id !== data.id) ||
        typeof data.signing_key !== "string" || !data.signing_key.startsWith("whsec_") ||
        typeof data.callback_token !== "string" || !data.callback_token.startsWith("vxd_")) throw new Error();
    ids.set(url, data.id);
    return { signing_key: data.signing_key, callback_token: data.callback_token };
  }
  return { has: (url: string) => ids.has(url), change };
}
