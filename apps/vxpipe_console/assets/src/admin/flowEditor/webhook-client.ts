import type { EditorFetch } from "./editor-api";
import { record } from "./validationFields";

export type Webhook = { id: string; url: string };
export type Verification = { id: string; public_keys: string[]; version: number };
export type Credentials = Verification & { callback_token: string };
export type WebhookAction = "create" | "manage" | "rotate" | "rotate-signing" | "retire-previous" | "disable";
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

function verification(data: Record<string, unknown>, id: unknown): Verification {
  const { public_keys, version } = data;
  if (!validId(id) || typeof version !== "number" || !Number.isSafeInteger(version) || version < 1 ||
      !Array.isArray(public_keys) || public_keys.length < 1 || public_keys.length > 2 ||
      !public_keys.every(key => typeof key === "string" && /^whpk_[a-zA-Z0-9+/]{43}=$/.test(key))) throw new Error();
  return { id, version, public_keys };
}

// Keep only URL and ID for this editor session. The one-time token never enters flow history.
export function createWebhookClient(tenant: string, csrf: string, fetch: EditorFetch, initial: Webhook[]) {
  const ids = new Map(initial.map(item => [item.url, item.id]));
  const base = "/api/tenants/" + encodeURIComponent(tenant);
  const destinations = base + "/data-destinations";
  const signing = base + "/webhook-signing-keys";

  async function change(action: WebhookAction, url: string, signal: AbortSignal, version?: number): Promise<Verification | Credentials | null> {
    const id = ids.get(url);
    if (!validWebhookUrl(url) || !csrf || (action === "create" ? id : !id)) throw new Error();
    const paths = {
      create: destinations,
      manage: signing,
      rotate: destinations + "/" + id + "/rotate",
      disable: destinations + "/" + id,
      "rotate-signing": signing + "/rotate",
      "retire-previous": signing + "/retire-previous",
    };
    const tenantChange = action === "rotate-signing" || action === "retire-previous";
    if (tenantChange && !version) throw new Error();
    const response = await fetch(paths[action], {
      method: action === "manage" ? "GET" : action === "disable" ? "DELETE" : "POST",
      signal, credentials: "same-origin", cache: "no-store", redirect: "error",
      headers: { accept: "application/json", "content-type": "application/json", "x-csrf-token": csrf },
      body: action === "manage" ? undefined : JSON.stringify(action === "create" ? { url } : tenantChange ? { version } : {}),
    });
    if (signal.aborted) throw new Error();
    if (response.status === 401) throw new WebhookError("Sign in again before saving this webhook.");
    if (response.status === 403) throw new WebhookError("You need permission to manage this tenant’s services to set up webhook credentials.");
    if (response.status === 404 || response.status === 409) throw new WebhookError("The webhook or tenant keys changed. Reload the editor to refresh the credentials.");
    if (response.status === 422) throw new WebhookError("Check the webhook settings and try again.");
    if (action === "disable") {
      if (response.status !== 204) throw new Error();
      ids.delete(url);
      return null;
    }
    if (response.status !== (action === "create" ? 201 : 200)) throw new Error();
    const data: unknown = await response.json();
    if (signal.aborted || !record(data)) throw new Error();
    if (action === "manage" || tenantChange) return verification(data, id);
    const info = verification(data, data.id);
    if ((id && id !== info.id) || typeof data.callback_token !== "string" || !data.callback_token.startsWith("vxd_")) throw new Error();
    ids.set(url, info.id);
    return { ...info, callback_token: data.callback_token };
  }
  return { has: (url: string) => ids.has(url), change };
}
