import type { EditorFetch } from "./editor-api";
import { record } from "./validationFields";

export type Webhook = { id: string; url: string };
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

export function createWebhookClient(tenant: string, csrf: string, fetch: EditorFetch, initial: Webhook[]) {
  const urls = new Set(initial.map(item => item.url));
  async function register(url: string, signal: AbortSignal) {
    if (!validWebhookUrl(url) || !csrf) throw new Error();
    const response = await fetch("/api/tenants/" + encodeURIComponent(tenant) + "/data-destinations", {
      method: "POST",
      signal, credentials: "same-origin", cache: "no-store", redirect: "error",
      headers: { accept: "application/json", "content-type": "application/json", "x-csrf-token": csrf },
      body: JSON.stringify({ url }),
    });
    if (signal.aborted) throw new Error();
    if (response.status === 401) throw new WebhookError("Sign in again before saving this webhook.");
    if (response.status === 403) throw new WebhookError("You need permission to manage this tenant’s services to register a webhook.");
    if (response.status === 404 || response.status === 409) throw new WebhookError("Webhook settings changed. Reload the editor and try again.");
    if (response.status === 422) throw new WebhookError("Check the webhook settings and try again.");
    if (response.status !== 201) throw new Error();
    const data: unknown = await response.json();
    if (signal.aborted || !record(data) || !validId(data.id)) throw new Error();
    urls.add(url);
  }
  return { has: (url: string) => urls.has(url), register };
}
