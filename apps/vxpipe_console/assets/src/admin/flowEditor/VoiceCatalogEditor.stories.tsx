import { shouldInterceptNavigation } from "../shouldInterceptNavigation";
import { useEffect, useMemo, type MouseEvent } from "react";
import type { Meta, StoryObj } from "@storybook/react-vite";
import { createMemoryRouter, RouterProvider } from "react-router";
import { FlowEditorRoute } from "../../FlowEditorRoute";
import { modelCatalogFixture } from "../modelCatalogFixtures";
import type { CatalogCapability } from "../modelCatalog";
import { newFlow } from "./seed";
import type { EditorFetch } from "./editor-api";
import { useEditorStoryExit } from "./useEditorStoryExit";

/** The production route and HTTP client, with offline responses at the fetch boundary. */
function Editor({ mistral = false, slowCatalog = false, retrySummary = false }: {
  mistral?: boolean; slowCatalog?: boolean; retrySummary?: boolean;
}) {
  const { leaving, links } = useEditorStoryExit("demo", "dark");
  const { backHref, servicesHref, onNavigate } = links;
  const router = useMemo(() => {
    const fetch = createPreviewFetch(mistral, slowCatalog, retrySummary);
    return createMemoryRouter([
      { path: "/admin/tenants/:tenantKey/flows/:flowId", element: <FlowEditorRoute csrfToken="storybook" fetchImpl={fetch} /> },
      { path: "/admin/tenants/demo/flows", element: null },
      { path: "/admin/tenants/demo/services", element: null },
    ], { initialEntries: ["/admin/tenants/demo/flows/reception"] });
  }, [mistral, slowCatalog, retrySummary]);
  useEffect(() => router.subscribe(({ location }) => {
    if (location.pathname === "/admin/tenants/demo/flows") onNavigate(backHref);
    if (location.pathname === "/admin/tenants/demo/services") onNavigate(servicesHref);
  }), [router, backHref, servicesHref, onNavigate]);
  function destination(target: EventTarget) {
    const anchor = target instanceof Element ? target.closest("a") : null;
    const path = anchor?.pathname;
    if (anchor?.getAttribute("href") === backHref) return backHref;
    if (anchor?.getAttribute("href") === servicesHref) return servicesHref;
    if (path === "/admin/tenants/demo/flows") return backHref;
    if (path === "/admin/tenants/demo/services") return servicesHref;
  }
  function openTab(event: MouseEvent) {
    const href = destination(event.target);
    if (!href) return;
    event.preventDefault();
    event.stopPropagation();
    window.open(href, "_blank", "noopener");
  }
  return leaving ? null : <div onClickCapture={event => {
    if (event.ctrlKey || event.metaKey || event.shiftKey) openTab(event);
  }} onAuxClickCapture={event => {
    if (event.button === 1) openTab(event);
  }} onContextMenuCapture={event => {
    const href = destination(event.target);
    if (href && event.target instanceof Element) event.target.closest("a")?.setAttribute("href", href);
  }} onClick={event => {
    const href = destination(event.target);
    if (!href || !shouldInterceptNavigation(event)) return;
    event.preventDefault();
    onNavigate(href);
  }}>
    <RouterProvider router={router} />
  </div>;
}
function createPreviewFetch(mistral: boolean, slowCatalog: boolean, retrySummary: boolean): EditorFetch {
  const flowDefinition = newFlow(modelCatalogFixture, { direction: "incoming" }).flowDefinition;
  flowDefinition.name = "Reception voice settings";
  if (flowDefinition.participants.assistant?.type === "agent") flowDefinition.participants.assistant.prompt = "Help callers book an appointment.";
  const selection = mistral ? { provider: "mistral", model: "voxtral-mini-tts-3-0", credential_name: "office", options: {voice: "voice_447"} } : { provider: "elevenlabs", model: "eleven_flash_v2_5", credential_name: "office", options: { voice: "saved-private-voice" } };
  if (mistral) {
    flowDefinition.conversation_languages = ["fr"];
    if (flowDefinition.participants.assistant?.type === "agent") flowDefinition.participants.assistant.prompt = "Help callers book an appointment. Confirm the date, time, and type of appointment, then read the details back to the caller.";
  }
  flowDefinition.defaults!.capabilities!.text_to_speech = selection;
  flowDefinition.participants.__entry__ = { type: "entry", opening: { type: "text", text: "Welcome to our office" } };
  let saved = { flow_definition: flowDefinition, flow_id: "reception", revision: 1, latest_revision: 1, published_revision: 1 };
  const storageKey = "storybook-mistral-reception-draft-v2";
  const previous = mistral && sessionStorage.getItem(storageKey);
  if (previous) saved = JSON.parse(previous);
  const reply = (body: unknown, status = 200) => new Response(JSON.stringify(body), { status });
  let attempts = 0;
  let participantCached = !slowCatalog && !retrySummary;
  function selectedVoice() {
    const current = saved.flow_definition.defaults?.capabilities?.text_to_speech;
    const id = current?.options?.voice;
    const names: Record<string, string> = {
      "saved-private-voice": "Private reception voice", voice_447: "Margaret", voice_592: "Marie",
      river: "River", brian: "Brian",
    };
    return typeof id === "string" && current ? {
      id, provider: current.provider, credential_name: current.credential_name ?? "default",
      name: names[id] ?? "Selected voice",
      attributes: [{key: "language", label: "Language", value: id === "voice_592" ? "fr" : "en-US"}],
    } : null;
  }
  const fetch: EditorFetch = async (input, init) => {
    const url = new URL(String(input), "https://console.example.test");
    if (url.pathname.endsWith("/voice-summaries")) {
      performance.mark("storybook:voice-summary-request");
      if (slowCatalog) await new Promise(resolve => setTimeout(resolve, 9000));
      if (retrySummary && ++attempts === 1) {
        await new Promise(resolve => setTimeout(resolve, 4000));
        return reply({}, 503);
      }
      participantCached = true;
      const voice = selectedVoice();
      return reply({summaries: {
        [JSON.stringify(["text_to_speech"])]: voice,
        [JSON.stringify(["assistant", "text_to_speech"])]: voice,
        [JSON.stringify(["__entry__", "text_to_speech"])]: voice,
      }});
    }
    if (slowCatalog && url.pathname.includes("/providers")) {
      await new Promise(resolve => setTimeout(resolve, url.pathname.endsWith("/models") ? 4000 : 800));
    }
    if (url.pathname.includes("/voices")) {
      await new Promise<void>((resolve, reject) => {
        const timer = setTimeout(resolve, 400);
        init?.signal?.addEventListener("abort", () => { clearTimeout(timer); reject(new DOMException("Cancelled", "AbortError")); }, { once: true });
      });
      if (url.searchParams.get("search") === "error") return reply({}, 503);
      if (mistral) {
        const voices = [
          {id: "voice_447", name: "Margaret", attributes: [{key: "language", label: "Language", value: "en-US"}]},
          {id: "voice_592", name: "Marie", attributes: [{key: "language", label: "Language", value: "fr"}]},
        ];
        if (url.pathname.endsWith("/descriptor")) return reply({providerName: "Mistral", modelName: "Voxtral Mini TTS 3 (preview)", search: true, filters: [{key: "language", label: "Language", type: "language", options: ["en","fr"].map(value => ({value, label: value}))}]});
        if (url.pathname.endsWith("/voices")) return reply({voices: voices.filter(voice => voice.name.toLowerCase().includes((url.searchParams.get("search") ?? "").toLowerCase())), nextCursor: null});
        return reply({voice: voices.find(voice => url.pathname.endsWith("/" + voice.id)) ?? null});
      }
      const voice = { id: "river", name: "River", attributes: [{ key: "language", label: "Language", value: "English" }] };
      if (url.pathname.endsWith("/descriptor")) return reply({ providerName: "ElevenLabs", modelName: url.searchParams.get("capability") === "speech_to_speech" ? "Eleven Realtime v1 Mini" : "Eleven Flash v2.5", search: true, filters: [{ key: "language", label: "Language", type: "language", options: ["en","fr"].map(value => ({value, label: value})) }] });
      if (url.pathname.endsWith("/voices")) {
        const page = url.searchParams.has("cursor") ? [{ ...voice, id: "long-name", name: "A very long friendly voice name for reception and customer care conversations" }] : [voice];
        return reply({ voices: url.searchParams.get("search") === "missing" ? [] : page, nextCursor: url.searchParams.has("cursor") || url.searchParams.get("search") ? null : "second" });
      }
      const id = decodeURIComponent(url.pathname.split("/").at(-1)!);
      return reply({ voice: { ...voice, id, name: id === "saved-private-voice" ? "Private reception voice" : id === "river" ? "River" : id === "brian" ? "Brian" : "Selected voice" } });
    }
    if (url.pathname.endsWith("/flow-editor-lookups")) return reply({ credential_names: { [selection.provider]: ["office"] }, telephony_services: [], mcp_integrations: [], tool_catalog: { tools: [], mcp_available: true } });
    if (url.pathname.includes("/providers")) {
      const providers = modelCatalogFixture[url.searchParams.get("capability") as CatalogCapability] ?? {};
      return url.pathname.endsWith("/models") ? reply({ models: providers[url.pathname.split("/").at(-2)!] }) : reply({ providers: Object.keys(providers).map(id => ({ id, credential_available: true })) });
    }
    if (init?.method === "PUT") saved = { ...saved, flow_definition: JSON.parse(String(init.body)).flow_definition, revision: saved.revision + 1, latest_revision: saved.revision + 1 };
    if (init?.method === "POST") saved = { ...saved, published_revision: saved.revision };
    if (mistral && init?.method === "PUT") sessionStorage.setItem(storageKey, JSON.stringify(saved));
    if (init?.method === "PUT" || init?.method === "POST") return reply({ flow: saved });
    const voice = selectedVoice();
    return reply({ flow: { ...saved, voice_summaries: {
      defaults: { text_to_speech: voice },
      participants: { assistant: { text_to_speech: participantCached ? voice : null }, __entry__: { text_to_speech: voice } },
    } } });
  };
  return fetch;
}

const meta = { title: "Vxpipe/Console/Flow Editor/Voice catalog API", component: Editor, parameters: { layout: "fullscreen" } } satisfies Meta<typeof Editor>;
export default meta;
export const ProductionClient: StoryObj<typeof meta> = {};
export const SlowCatalog: StoryObj<typeof meta> = { args: {slowCatalog: true} };

export const PartialSummaryRetry: StoryObj<typeof meta> = { args: {retrySummary: true} };

export const Mistral: StoryObj<typeof meta> = { args: {mistral: true} };
