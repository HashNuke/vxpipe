import { catalogCapabilities, parseModelCatalog, type CatalogCapability, type ModelCatalog, type ModelDescriptor } from "../modelCatalog";
import type { FlowSource } from "./types";
import type { EditorFetch } from "./editor-api";
import { record } from "./validationFields";

export function normalizeModelCapability(capability: CatalogCapability): CatalogCapability {
  return capability === "output_speech_to_text" ? "speech_to_text" : capability;
}

type ModelProvider = { id: string };

const invalid = () => new Error("Model catalog access is unavailable");

export function createModelCatalogClient(tenant: string, fetch: EditorFetch) {
  const base = `/api/tenants/${encodeURIComponent(tenant)}`;
  const providerCache = new Map<string, Promise<ModelProvider[]>>();
  const modelCache = new Map<string, Promise<ModelDescriptor[]>>();
  let session = new AbortController();
  let catalog: ModelCatalog = {};
  const listeners = new Set<() => void>();
  const options = (): RequestInit => ({
    signal: session.signal,
    credentials: "same-origin",
    cache: "no-store",
    headers: { accept: "application/json" },
  });

  function providers(capability: CatalogCapability, signal?: AbortSignal): Promise<ModelProvider[]> {
    if (signal?.aborted) return Promise.reject(signal.reason);
    const normalized = normalizeModelCapability(capability);
    const cached = providerCache.get(normalized);
    if (cached) return cached;
    const request = (async () => {
      const response = await fetch(`${base}/providers?capability=${normalized}`, options());
      if (!response.ok) throw invalid();
      const body: unknown = await response.json();
      if (!record(body) || !Array.isArray(body.providers) || body.providers.length > 32 ||
        !body.providers.every((provider) => record(provider) && typeof provider.id === "string" && provider.id.length > 0 && provider.id.length <= 512)) throw invalid();
      return body.providers
        .filter((provider) => (provider as Record<string, unknown>).credential_available === true)
        .map((provider) => ({ id: (provider as { id: string }).id }));
    })();
    providerCache.set(normalized, request);
    request.catch(() => { if (providerCache.get(normalized) === request) providerCache.delete(normalized); });
    return request;
  }

  function models(provider: string, capability: CatalogCapability, signal?: AbortSignal): Promise<ModelDescriptor[]> {
    if (signal?.aborted) return Promise.reject(signal.reason);
    const normalized = normalizeModelCapability(capability);
    const key = `${normalized}/${provider}`;
    const cached = modelCache.get(key);
    if (cached) return cached;
    const request = (async () => {
      const owner = session;
      const response = await fetch(`${base}/providers/${encodeURIComponent(provider)}/models?capability=${normalized}`, options());
      if (!response.ok) throw invalid();
      const body: unknown = await response.json();
      if (!record(body)) throw invalid();
      const parsed = parseModelCatalog({ [normalized]: { [provider]: body.models } });
      const descriptors = parsed[normalized]![provider]!;
      owner.signal.throwIfAborted();
      if (!descriptors.length) {
        modelCache.delete(key);
        return descriptors;
      }
      const entries = { ...catalog[normalized], [provider]: descriptors };
      catalog = { ...catalog, [normalized]: entries };
      if (normalized === "speech_to_text") catalog.output_speech_to_text = entries;
      listeners.forEach(listener => listener());
      return descriptors;
    })();
    modelCache.set(key, request);
    request.catch(() => { if (modelCache.get(key) === request) modelCache.delete(key); });
    return request;
  }

  async function loadSelections(source?: FlowSource, signal?: AbortSignal) {
    const groups = [source?.defaults?.capabilities, ...Object.values(source?.participants ?? {}).map(item => item.capabilities)];
    if (source?.opening_audio?.type === "text") groups.push({text_to_speech: source.opening_audio.text_to_speech});
    await Promise.allSettled(catalogCapabilities.map(async capability => {
      const available = await providers(capability, signal);
      const selected = new Set(groups.map(group => group?.[capability]?.provider));
      await Promise.all(available.filter(entry => selected.has(entry.id)).map(entry => models(entry.id, capability, signal)));
    }));
  }

  function subscribe(listener: () => void) {
    listeners.add(listener);
    return () => { listeners.delete(listener); };
  }

  function close() {
    session.abort();
    session = new AbortController();
    providerCache.clear();
    modelCache.clear();
    catalog = {};
  }
  return { providers, models, loadSelections, subscribe, close, getSnapshot: () => catalog };
}

export type ModelCatalogClient = ReturnType<typeof createModelCatalogClient>;

/** Load the first eligible provider with a recommendation, stopping as soon as one is found. */
export async function firstProviderModels(client: ModelCatalogClient, kind: CatalogCapability, eligible: (models: ModelDescriptor[]) => boolean, signal?: AbortSignal, preferred?: string) {
  const providers = await findProviderModels(client, kind, eligible, signal, preferred);
  if (!Object.keys(providers).length) throw new Error("No recommended model is available for this model type.");
  return providers;
}

export async function findProviderModels(client: ModelCatalogClient, kind: CatalogCapability, eligible: (models: ModelDescriptor[]) => boolean, signal?: AbortSignal, preferred?: string): Promise<Record<string, ModelDescriptor[]>> {
  const ids = (await client.providers(kind, signal)).map(provider => provider.id).sort();
  const candidates = preferred && ids.includes(preferred) ? [preferred, ...ids.filter(id => id !== preferred)] : ids;
  for (const id of candidates) {
    const models = await client.models(id, kind, signal);
    if (eligible(models)) return { [id]: models };
  }
  return {};
}
