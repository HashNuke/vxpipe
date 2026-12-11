import { expect, test, vi } from "vitest";
import { createModelCatalogClient } from "./model-catalog-client";

const reply = (value: unknown, status = 200) => Promise.resolve(new Response(JSON.stringify(value), { status }));
const descriptors = (id: string) => [{ id, name: id, default: true, voices: null }];

test("closing one inspector preserves an in-flight model request shared with another", async () => {
  let finish!: () => void;
  const fetch = vi.fn((_input: RequestInfo | URL, init?: RequestInit) => new Promise<Response>((resolve, reject) => {
    init?.signal?.addEventListener("abort", () => reject(new DOMException("Aborted", "AbortError")));
    finish = () => resolve(Response.json({models: descriptors("flux")}));
  }));
  const client = createModelCatalogClient("tenant", fetch);
  const first = new AbortController();
  const request = client.models("deepgram", "speech_to_text", first.signal);
  const shared = client.models("deepgram", "speech_to_text");
  first.abort();
  finish();
  await expect(Promise.all([request, shared])).resolves.toEqual([descriptors("flux"), descriptors("flux")]);
  expect(fetch).toHaveBeenCalledTimes(1);
});

test("an empty model response can be retried", async () => {
  const fetch = vi.fn().mockResolvedValueOnce(Response.json({models: []}))
    .mockResolvedValueOnce(Response.json({models: descriptors("available")}));
  const client = createModelCatalogClient("tenant", fetch);
  expect(await client.models("google", "model_inference")).toEqual([]);
  expect(await client.models("google", "model_inference")).toEqual(descriptors("available"));
});

test("speech recognition shares one provider and model request", async () => {
  const fetch = vi.fn((input: RequestInfo | URL) => {
    const url = new URL(String(input), "https://console.test");
    if (url.pathname.endsWith("/providers")) return reply({ providers: [{ id: "deepgram", credential_available: true }] });
    return reply({ models: descriptors("flux") });
  });
  const client = createModelCatalogClient("tenant", fetch);
  const signal = new AbortController().signal;
  await expect(client.providers("speech_to_text", signal)).resolves.toEqual([{ id: "deepgram" }]);
  await expect(client.providers("speech_to_text", signal)).resolves.toEqual([{ id: "deepgram" }]);
  expect(fetch.mock.calls.filter(([url]) => String(url).includes("/providers?")).map(([url]) => String(url))).toEqual([
    "/api/tenants/tenant/providers?capability=speech_to_text",
  ]);
  await client.models("deepgram", "speech_to_text", signal);
  await client.models("deepgram", "speech_to_text", signal);
  expect(fetch.mock.calls.filter(([url]) => String(url).includes("/models?"))).toHaveLength(1);
});

test("provider and model lists are memoized for the editor session", async () => {
  const fetch = vi.fn((input: RequestInfo | URL) => {
    const url = new URL(String(input), "https://console.test");
    if (url.pathname.endsWith("/providers")) return reply({ providers: [{ id: "google", credential_available: true }] });
    return reply({ models: descriptors("gemini") });
  });
  const client = createModelCatalogClient("tenant", fetch);
  const signal = new AbortController().signal;
  const first = client.providers("model_inference", signal);
  const second = client.providers("model_inference", signal);
  expect(first).toBe(second);
  await first;
  await client.providers("model_inference", signal);
  const modelsFirst = client.models("google", "model_inference", signal);
  const modelsSecond = client.models("google", "model_inference", signal);
  expect(modelsFirst).toBe(modelsSecond);
  await modelsFirst;
  expect(fetch.mock.calls.filter(([url]) => String(url).includes("/providers?"))).toHaveLength(1);
  expect(fetch.mock.calls.filter(([url]) => String(url).includes("/models?"))).toHaveLength(1);
});

test("distinct capabilities issue distinct provider requests", async () => {
  const fetch = vi.fn((input: RequestInfo | URL) => {
    const url = new URL(String(input), "https://console.test");
    if (url.pathname.endsWith("/providers")) return reply({ providers: [{ id: "deepgram", credential_available: true }] });
    return reply({ models: descriptors("flux") });
  });
  const client = createModelCatalogClient("tenant", fetch);
  const signal = new AbortController().signal;
  await client.providers("text_to_speech", signal);
  await client.providers("speech_to_text", signal);
  expect(fetch.mock.calls.filter(([url]) => String(url).includes("/providers?")).map(([url]) => String(url))).toEqual([
    "/api/tenants/tenant/providers?capability=text_to_speech",
    "/api/tenants/tenant/providers?capability=speech_to_text",
  ]);
});

test("models fetch lazily on provider switch, not before", async () => {
  const seen: string[] = [];
  const fetch = vi.fn((input: RequestInfo | URL) => {
    const url = new URL(String(input), "https://console.test");
    seen.push(String(url));
    if (url.pathname.endsWith("/providers")) return reply({ providers: [{ id: "a", credential_available: true }, { id: "b", credential_available: true }] });
    const provider = url.pathname.split("/").at(-2)!;
    return reply({ models: descriptors(`${provider}-model`) });
  });
  const client = createModelCatalogClient("tenant", fetch);
  const signal = new AbortController().signal;
  await client.providers("text_to_speech", signal);
  expect(seen.some((url) => url.includes("/models?"))).toBe(false);
  await expect(client.models("b", "text_to_speech", signal)).resolves.toEqual(descriptors("b-model"));
  expect(seen.filter((url) => url.includes("/models?")).map((url) => new URL(url).pathname + new URL(url).search)).toEqual(["/api/tenants/tenant/providers/b/models?capability=text_to_speech"]);
});
