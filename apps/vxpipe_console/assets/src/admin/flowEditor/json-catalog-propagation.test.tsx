import { cleanup, fireEvent, render, screen, waitFor } from "@testing-library/react";
import { afterEach, expect, test, vi } from "vitest";
import { ModelCatalogClientContext } from "./model-catalog-context";
import type { ModelCatalogClient } from "./model-catalog-client";
import { SourceView } from "./source-view";
import { ParticipantSource } from "./participant-source";
import { editorFixture } from "./editorFixtures";
import type { SourceDocument } from "./types";
import type { ModelCatalog } from "../modelCatalog";

afterEach(cleanup);

function elevenlabsDescriptor() {
  return { id: "eleven_flash_v2_5", name: "Eleven Flash v2.5", default: true, voices: { type: "free_text", parameter: "voice", default: "voice-id" } } as const;
}

function mockClient() {
  const catalog: ModelCatalog = {};
  return {
    providers: vi.fn(async () => [{ id: "elevenlabs" }, { id: "morse" }]),
    models: vi.fn(async (provider: string) => {
      if (provider === "elevenlabs") return [elevenlabsDescriptor()];
      if (provider === "morse") return [{ id: "morse", name: "Morse", default: true, voices: null }];
      return [];
    }),
    loadSelections: vi.fn(async () => {}),
    subscribe: () => () => {},
    close: () => {},
    getSnapshot: () => catalog,
  };
}

test("flow JSON dialog fetches a previously unloaded TTS model and blocks missing voice", async () => {
  const client = mockClient() as unknown as ModelCatalogClient;
  let current: SourceDocument = structuredClone(editorFixture);
  const onChange = vi.fn((next: SourceDocument) => { current = next; });
  render(<ModelCatalogClientContext value={client}>
    <SourceView open onOpenChange={vi.fn()} flowDefinition={current.flowDefinition} catalog={{}} onChange={onChange} onFeedback={vi.fn()} />
  </ModelCatalogClientContext>);
  const broken = structuredClone(editorFixture.flowDefinition);
  broken.defaults!.capabilities!.text_to_speech = { provider: "elevenlabs", model: "eleven_flash_v2_5" } as never;
  fireEvent.change(screen.getByRole("textbox", { name: "Flow JSON" }), { target: { value: JSON.stringify(broken) } });
  fireEvent.click(screen.getByRole("button", { name: "Apply JSON" }));
  await waitFor(() => expect(screen.getByRole("alert")).toHaveTextContent(/options\.voice|tts_voice_required|Choose a voice/i));
  expect(onChange).not.toHaveBeenCalled();
});

test("participant JSON dialog validates an inactive TTS override with a different provider", async () => {
  const client = mockClient() as unknown as ModelCatalogClient;
  const document: SourceDocument = structuredClone(editorFixture);
  document.flowDefinition.defaults = {
    model_type: "speech_to_speech",
    capabilities: { speech_to_speech: { provider: "morse", model: "morse" } },
  } as never;
  const onChange = vi.fn();
  render(<ModelCatalogClientContext value={client}>
    <ParticipantSource document={document} onChange={onChange} participantKey="intake" catalog={{}} heading="Agent" focusRequest={undefined}>{"child"}</ParticipantSource>
  </ModelCatalogClientContext>);
  fireEvent.click(screen.getByRole("button", { name: "Agent JSON" }));
  const current = JSON.parse((screen.getByRole("textbox", { name: "Agent JSON" }) as HTMLTextAreaElement).value);
  const next = { ...current, capabilities: { text_to_speech: { provider: "elevenlabs", model: "eleven_flash_v2_5" } } };
  fireEvent.change(screen.getByRole("textbox", { name: "Agent JSON" }), { target: { value: JSON.stringify(next) } });
  fireEvent.click(screen.getByRole("button", { name: "Apply JSON" }));
  // Re-apply the same inactive selection without a voice: still blocked at options.voice.
  await waitFor(() => expect(screen.getByRole("alert")).toHaveTextContent(/options\.voice|Choose a voice/i));
  expect(onChange).not.toHaveBeenCalled();
});

test("flow JSON dialog accepts a valid catalog-backed voice and applies the draft", async () => {
  const client = mockClient() as unknown as ModelCatalogClient;
  let current: SourceDocument = structuredClone(editorFixture);
  const onChange = vi.fn((next: SourceDocument) => { current = next; });
  render(<ModelCatalogClientContext value={client}>
    <SourceView open onOpenChange={vi.fn()} flowDefinition={current.flowDefinition} catalog={{}} onChange={onChange} onFeedback={vi.fn()} />
  </ModelCatalogClientContext>);
  const valid = structuredClone(editorFixture.flowDefinition);
  valid.defaults!.capabilities!.text_to_speech = { provider: "elevenlabs", model: "eleven_flash_v2_5", options: { voice: "voice-id" } } as never;
  fireEvent.change(screen.getByRole("textbox", { name: "Flow JSON" }), { target: { value: JSON.stringify(valid) } });
  fireEvent.click(screen.getByRole("button", { name: "Apply JSON" }));
  await waitFor(() => expect(onChange).toHaveBeenCalledOnce());
  expect(current.flowDefinition.defaults!.capabilities!.text_to_speech).toMatchObject({ provider: "elevenlabs", model: "eleven_flash_v2_5" });
});

test("uses a supplied catalog even when the editor has no async model client", async () => {
  const flowDefinition = structuredClone(editorFixture.flowDefinition);
  const onChange = vi.fn();
  const catalog = { text_to_speech: { elevenlabs: [elevenlabsDescriptor()] } } as unknown as ModelCatalog;
  render(<SourceView open onOpenChange={vi.fn()} flowDefinition={flowDefinition} catalog={catalog} onChange={onChange} onFeedback={vi.fn()} />);
  const next = structuredClone(flowDefinition);
  next.defaults!.capabilities!.text_to_speech = { provider: "elevenlabs", model: "eleven_flash_v2_5" };
  fireEvent.change(screen.getByRole("textbox", { name: "Flow JSON" }), { target: { value: JSON.stringify(next) } });
  fireEvent.click(screen.getByRole("button", { name: "Apply JSON" }));
  expect(await screen.findByRole("alert")).toHaveTextContent("defaults.capabilities.text_to_speech.options.voice");
  expect(onChange).not.toHaveBeenCalled();
});

test("a pending catalog lookup cannot overwrite a newer document", async () => {
  const client = mockClient();
  let resolve!: (models: ReturnType<typeof elevenlabsDescriptor>[]) => void;
  client.models.mockImplementationOnce(() => new Promise(done => { resolve = done; }));
  const onChange = vi.fn();
  const flowDefinition = structuredClone(editorFixture.flowDefinition);
  const view = (current: typeof flowDefinition) => <ModelCatalogClientContext value={client as unknown as ModelCatalogClient}>
    <SourceView open onOpenChange={vi.fn()} flowDefinition={current} catalog={{}} onChange={onChange} onFeedback={vi.fn()} />
  </ModelCatalogClientContext>;
  const { rerender } = render(view(flowDefinition));
  const next = structuredClone(flowDefinition);
  next.defaults!.capabilities!.text_to_speech = { provider: "elevenlabs", model: "eleven_flash_v2_5", options: { voice: "voice-id" } };
  fireEvent.change(screen.getByRole("textbox", { name: "Flow JSON" }), { target: { value: JSON.stringify(next) } });
  fireEvent.click(screen.getByRole("button", { name: "Apply JSON" }));
  rerender(view({ ...flowDefinition, name: "Newer revision" }));
  resolve([elevenlabsDescriptor()]);
  await waitFor(() => expect(screen.queryByRole("button", {name: "Applying…"})).not.toBeInTheDocument());
  expect(onChange).not.toHaveBeenCalled();
});
