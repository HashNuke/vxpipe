import { VoicePickerView } from "./voice-picker-view";
import { useState } from "react";
import { cleanup, fireEvent, render, screen, waitFor } from "@testing-library/react";
import { afterEach, expect, test, vi } from "vitest";
import { VoiceField } from "./voice-field";
import type { Voice, VoiceCatalogClient, VoiceCatalogPage, VoiceScope } from "../voiceCatalog";

afterEach(cleanup);
const skylar = { id: "voice-1", name: "Skylar", attributes: [{ key: "language", label: "Language", value: "English" }] };
const river = { id: "voice-2", name: "River", attributes: [] };
const descriptor = { providerName: "Test audio", modelName: "Speech model", search: true, filters: [
  { key: "language", label: "Language", type: "select" as const, options: [{ value: "en", label: "English" }, { value: "hi", label: "Hindi" }] },
] };
function client(overrides: Partial<VoiceCatalogClient> = {}): VoiceCatalogClient {
  return { describe: vi.fn(async () => descriptor), get: vi.fn(async () => skylar),
    list: vi.fn(async () => ({ voices: [skylar, river], nextCursor: null })), ...overrides };
}
function Harness({ catalog, initial = "voice-1", disabled = false, capability = "text_to_speech", provider = "test" }: { catalog: VoiceCatalogClient; initial?: string; disabled?: boolean; capability?: VoiceScope["capability"]; provider?: string }) {
  const [value, onChange] = useState(initial);
  return <><VoiceField client={catalog} provider={provider} model="speech" capability={capability} value={value} onChange={onChange}
    path={["defaults", "capabilities", capability, "options", "voice"]} disabled={disabled} /><output data-testid="value">{value}</output></>;
}
async function open() { const trigger = await screen.findByRole("button", { name: /Voice: Skylar/ }); trigger.focus(); fireEvent.click(trigger); await screen.findByRole("radio", { name: /River/ }); }

test.each(["text_to_speech", "speech_to_speech"] as const)("%s shows a loading label until the saved voice is resolved", async capability => {
  let resolveVoice!: (voice: Voice) => void;
  const catalog = client({ get: () => new Promise(resolve => { resolveVoice = resolve; }) });
  render(<Harness catalog={catalog} capability={capability} />);

  const trigger = screen.getByRole("button", { name: "Voice: Loading voice details…" });
  expect(trigger).not.toHaveTextContent(skylar.id);
  expect(trigger).not.toHaveTextContent("Loading");
  expect(trigger.querySelectorAll('[data-slot="skeleton"]')).toHaveLength(2);
  fireEvent.click(trigger);
  expect(screen.getByText("Selected:").parentElement).toHaveTextContent("Loading voice details…");
  expect(screen.getByRole("button", { name: "Use voice" })).toBeDisabled();

  resolveVoice(skylar);
  await waitFor(() => expect(screen.getByText("Selected:").parentElement).toHaveTextContent("Skylar"));
  fireEvent.click(screen.getByRole("button", { name: "Cancel" }));
  expect(screen.getByRole("button", { name: "Voice: Skylar" })).toHaveTextContent("English");
  expect(screen.getByTestId("value")).toHaveTextContent(skylar.id);
});

test("readable voice field opens a picker; selection is staged until Use voice and stores only the ID", async () => {
  const catalog = client();
  render(<Harness catalog={catalog} />); await open();
  fireEvent.click(screen.getByRole("radio", { name: /River/ }));
  expect(screen.getByTestId("value")).toHaveTextContent("voice-1");
  fireEvent.click(screen.getByRole("button", { name: "Cancel" }));
  expect(screen.getByTestId("value")).toHaveTextContent("voice-1");
  await waitFor(() => expect(screen.getByRole("button", { name: /Voice: Skylar/ })).toHaveFocus());
  await open(); fireEvent.click(screen.getByRole("radio", { name: /River/ }));
  fireEvent.click(screen.getByRole("button", { name: "Use voice" }));
  expect(screen.getByTestId("value")).toHaveTextContent("voice-2");
  expect(screen.queryByRole("dialog")).not.toBeInTheDocument();
  expect(screen.getByRole("button", { name: "Voice: River" })).toBeVisible();
  expect(catalog.get).toHaveBeenCalledTimes(1);
});

test("search and provider filters are staged until Apply filters, then request a new first page", async () => {
  const catalog = client({ list: vi.fn(async (_scope, query) => ({ voices: query.cursor ? [river] : [skylar], nextCursor: query.cursor ? null : "page-2" })) });
  render(<Harness catalog={catalog} />);
  fireEvent.click(await screen.findByRole("button", { name: /Voice: Skylar/ }));
  fireEvent.click(await screen.findByRole("button", { name: "Load more voices" }));
  await screen.findByRole("radio", { name: /River/ });
  fireEvent.change(screen.getByRole("searchbox", { name: "Search voices" }), { target: { value: "bright" } });
  expect(catalog.list).toHaveBeenCalledTimes(2);
  expect(screen.getByRole("status")).toHaveTextContent("Unapplied changes");
  fireEvent.click(screen.getByRole("button", { name: "Filters" }));
  fireEvent.click(screen.getByRole("combobox", { name: "Language" }));
  fireEvent.change(screen.getByRole("combobox", { name: "Search language" }), { target: { value: "hind" } });
  expect(screen.queryByRole("option", { name: "English" })).not.toBeInTheDocument();
  fireEvent.click(await screen.findByRole("option", { name: "Hindi" }));
  expect(catalog.list).toHaveBeenCalledTimes(2);
  fireEvent.click(screen.getByRole("button", { name: "Apply filters" }));
  await waitFor(() => expect(catalog.list).toHaveBeenLastCalledWith(expect.anything(), { search: "bright", filters: { language: "hi" }, cursor: null }, expect.any(AbortSignal)));
  await waitFor(() => expect(screen.getByRole("status")).toHaveTextContent("Results updated"));
  expect(screen.queryByRole("radio", { name: /River/ })).not.toBeInTheDocument();
  expect(screen.queryByRole("combobox", { name: "Accent" })).not.toBeInTheDocument();
  fireEvent.click(screen.getByRole("button", { name: "Clear filters and search" }));
  expect(catalog.list).toHaveBeenCalledTimes(3);
  fireEvent.click(screen.getByRole("button", { name: "Apply filters" }));
  await waitFor(() => expect(catalog.list).toHaveBeenLastCalledWith(expect.anything(), { search: "", filters: {}, cursor: null }, expect.any(AbortSignal)));
});

test("the searchable dropdown preserves provider support for multiple languages", async () => {
  const catalog = client({ describe: vi.fn(async () => ({ ...descriptor, filters: [{ ...descriptor.filters[0], type: "multi_select" as const }] })) });
  render(<Harness catalog={catalog} />); await open();
  fireEvent.click(screen.getByRole("button", { name: "Filters" }));
  fireEvent.click(screen.getByRole("combobox", { name: "Language" }));
  fireEvent.click(screen.getByRole("option", { name: "English" }));
  fireEvent.change(screen.getByRole("combobox", { name: "Search language" }), { target: { value: "hind" } });
  fireEvent.click(screen.getByRole("option", { name: "Hindi" }));
  fireEvent.click(screen.getByRole("button", { name: "Done" }));
  expect(screen.getByRole("combobox", { name: "Language" })).toHaveTextContent("English, Hindi");
  expect(catalog.list).toHaveBeenCalledTimes(1);
  fireEvent.click(screen.getByRole("button", { name: "Apply filters" }));
  await waitFor(() => expect(catalog.list).toHaveBeenLastCalledWith(expect.anything(), { search: "", filters: { language: ["en", "hi"] }, cursor: null }, expect.any(AbortSignal)));
});

test("late results from a previous search cannot replace the current results", async () => {
  let finishOld!: (page: VoiceCatalogPage) => void;
  const catalog = client({ list: vi.fn(async (_scope, query) => query.search === "old" ? new Promise<VoiceCatalogPage>(resolve => { finishOld = resolve; }) : { voices: [river], nextCursor: null }) });
  render(<Harness catalog={catalog} />); await open();
  fireEvent.change(screen.getByRole("searchbox"), { target: { value: "old" } });
  fireEvent.click(screen.getByRole("button", { name: "Apply filters" }));
  await waitFor(() => expect(finishOld).toBeDefined());
  expect(screen.getByRole("status")).toHaveTextContent("Updating voices");
  fireEvent.change(screen.getByRole("searchbox"), { target: { value: "new" } });
  fireEvent.click(screen.getByRole("button", { name: "Apply filters" }));
  await screen.findByRole("radio", { name: /River/ });
  finishOld({ voices: [skylar], nextCursor: null });
  await waitFor(() => expect(screen.queryByRole("radio", { name: /Skylar/ })).not.toBeInTheDocument());
});

test("unavailable saved voices are kept, request errors can retry, and readonly fields cannot open", async () => {
  const catalog = client({ get: vi.fn(async () => null), list: vi.fn().mockRejectedValueOnce(new Error("private upstream details")).mockResolvedValue({ voices: [river], nextCursor: null }) });
  const view = render(<Harness catalog={catalog} initial="private-voice" />);
  fireEvent.click(await screen.findByRole("button", { name: "Voice: Voice name unavailable" }));
  expect(await screen.findByRole("alert")).toHaveTextContent("Couldn’t load voices");
  expect(screen.queryByText("private upstream details")).not.toBeInTheDocument();
  fireEvent.click(screen.getByRole("button", { name: "Retry" }));
  await screen.findByRole("radio", { name: /River/ });
  fireEvent.click(screen.getByRole("button", { name: "Cancel" }));
  expect(screen.getByTestId("value")).toHaveTextContent("private-voice");
  view.unmount(); render(<Harness catalog={client()} disabled />);
  expect(await screen.findByRole("button", { name: /Voice: Skylar/ })).toBeDisabled();
});


test("connection changes cancel old lookups and reset an open catalog without replacing the saved ID", async () => {
  let old!: (value: typeof skylar) => void;
  let oldSignal!: AbortSignal;
  const catalog = client({ get: vi.fn(async (scope, _id, signal) => {
    if (scope.credential_name === "old") { oldSignal = signal; return new Promise<typeof skylar>(resolve => { old = resolve; }); }
    return river;
  }) });
  const props = { client: catalog, provider: "test", model: "speech", capability: "text_to_speech" as const, value: "saved", onChange: vi.fn(), path: ["voice"] };
  const view = render(<VoiceField {...props} credential_name="old" />);
  fireEvent.click(screen.getByRole("button", { name: "Voice: Loading voice details…" }));
  fireEvent.change(screen.getByRole("searchbox"), { target: { value: "old search" } });
  view.rerender(<VoiceField {...props} credential_name="new" />);
  await waitFor(() => expect(view.container.querySelector('button[aria-label="Voice: River"]')).not.toBeNull());
  expect(oldSignal.aborted).toBe(true);
  old(skylar);
  await waitFor(() => expect(screen.queryByRole("button", { name: /Voice: Skylar/ })).not.toBeInTheDocument());
  expect(screen.getByRole("searchbox")).toHaveValue("");
  expect(props.onChange).not.toHaveBeenCalled();
});

test("a failed selected-voice lookup stays distinct from a missing voice and can retry", async () => {
  const catalog = client({ get: vi.fn().mockRejectedValueOnce(new Error("private error")).mockResolvedValue(river) });
  render(<Harness catalog={catalog} initial="saved" />);
  expect(await screen.findByText("Couldn’t load voice details.")).toBeVisible();
  expect(screen.queryByText(/Choose another voice from this catalog/)).not.toBeInTheDocument();
  fireEvent.click(screen.getByRole("button", { name: "Retry voice details" }));
  await screen.findByRole("button", { name: /Voice: River/ });
  expect(screen.getByTestId("value")).toHaveTextContent("saved");
});

test("repeated pagination cursors stop loading and keep the saved selection intact", async () => {
  const catalog = client({ list: vi.fn(async (_scope, query) => ({ voices: [river], nextCursor: query.cursor === "second" ? "third" : "second" })) });
  render(<Harness catalog={catalog} />); await open();
  fireEvent.click(screen.getByRole("button", { name: "Load more voices" }));
  await waitFor(() => expect(catalog.list).toHaveBeenCalledTimes(2));
  await waitFor(() => expect(screen.getByRole("button", { name: "Load more voices" })).toBeEnabled());
  fireEvent.click(screen.getByRole("button", { name: "Load more voices" }));
  expect(await screen.findByText("Refine your search to see more voices.")).toBeVisible();
  expect(screen.queryByRole("button", { name: "Load more voices" })).not.toBeInTheDocument();
  expect(screen.getAllByRole("radio")).toHaveLength(1);
  expect(screen.getByTestId("value")).toHaveTextContent("voice-1");
});

test("large catalogs have a bounded page count that resets with a new search", async () => {
  const catalog = client({ list: vi.fn(async (_scope, query) => ({ voices: [river], nextCursor: String(Number(query.cursor ?? 0) + 1) })) });
  render(<Harness catalog={catalog} />); await open();
  for (let page = 1; page < 20; page++) {
    await waitFor(() => expect(screen.getByRole("button", { name: "Load more voices" })).toBeEnabled());
    fireEvent.click(screen.getByRole("button", { name: "Load more voices" }));
    await waitFor(() => expect(catalog.list).toHaveBeenCalledTimes(page + 1));
  }
  expect(await screen.findByText("Refine your search to see more voices.")).toBeVisible();
  expect(screen.queryByRole("button", { name: "Load more voices" })).not.toBeInTheDocument();
  fireEvent.change(screen.getByRole("searchbox"), { target: { value: "River" } });
  fireEvent.click(screen.getByRole("button", { name: "Apply filters" }));
  expect(await screen.findByRole("button", { name: "Load more voices" })).toBeEnabled();
  expect(screen.queryByText("Refine your search to see more voices.")).not.toBeInTheDocument();
});

test("a row preview plays and pauses without staging a new selection", async () => {
  const play = vi.spyOn(HTMLMediaElement.prototype, "play").mockResolvedValue(undefined);
  const pause = vi.spyOn(HTMLMediaElement.prototype, "pause").mockImplementation(() => {});
  const previewUrl = vi.fn((_scope, id: string) => `/fixture/${id}.mp3`);
  try {
    render(<Harness catalog={client({ previewUrl, describe: async () => ({ ...descriptor, preview: true }) })} />);
    await open();
    fireEvent.click(screen.getByRole("button", { name: "Play preview for River" }));
    expect(await screen.findByRole("button", { name: "Pause preview for River" })).toBeVisible();
    expect(previewUrl).toHaveBeenCalledWith(expect.anything(), river.id);
    expect(screen.getByRole("radio", { name: /Skylar/ })).toBeChecked();
    expect(screen.getByRole("button", { name: "Use voice" })).toBeDisabled();
    expect(play).toHaveBeenCalledTimes(1);
    expect(document.querySelector("audio[controls]")).toBeNull();
    fireEvent.click(screen.getByRole("button", { name: "Pause preview for River" }));
    expect(pause).toHaveBeenCalledTimes(1);
    await screen.findByRole("button", { name: "Play preview for River" });
    fireEvent.click(screen.getByRole("button", { name: "Cancel" }));
  } finally {
    play.mockRestore();
    pause.mockRestore();
  }
});

test("unavailable preview preserves the saved voice and staged selection", async () => {
  const play = vi.spyOn(HTMLMediaElement.prototype, "play").mockRejectedValue(new Error("Preview unavailable"));
  const pause = vi.spyOn(HTMLMediaElement.prototype, "pause").mockImplementation(() => {});
  try {
    render(<Harness catalog={client({ previewUrl: () => "/fixture/preview", describe: async () => ({ ...descriptor, preview: true }) })} />);
    await open();
    fireEvent.click(screen.getByRole("radio", { name: /River/ }));
    fireEvent.click(screen.getByRole("button", { name: "Play preview for River" }));
    expect(await screen.findByText("Preview unavailable for this voice.")).toBeVisible();
    expect(screen.getByTestId("value")).toHaveTextContent("voice-1");
    expect(screen.getByRole("button", { name: "Use voice" })).toBeEnabled();
    fireEvent.click(screen.getByRole("button", { name: "Cancel" }));
  } finally {
    play.mockRestore();
    pause.mockRestore();
  }
});

test("AssemblyAI keeps a saved custom ID without offering a voice ID field", async () => {
  const catalog = client({ get: async () => null });
  render(<Harness catalog={catalog} provider="assemblyai" initial="account-Voice" />);
  fireEvent.click(await screen.findByRole("button", { name: "Voice: Voice name unavailable" }));
  await screen.findByRole("radio", { name: /River/ });
  expect(screen.queryByRole("textbox", { name: /voice ID/i })).not.toBeInTheDocument();
  fireEvent.click(screen.getByRole("radio", { name: /River/ }));
  fireEvent.click(screen.getByRole("button", { name: "Use voice" }));
  expect(screen.getByTestId("value")).toHaveTextContent("voice-2");
});

test("language filters offer readable language names and send provider codes", async () => {
  const catalog = client({ describe: vi.fn(async () => ({ ...descriptor, filters: [{ key: "language", label: "Native language", type: "language" as const, options: [{ value: "he", label: "he" }, { value: "en", label: "en" }] }] })) });
  render(<Harness catalog={catalog} />); await open();
  fireEvent.click(screen.getByRole("button", { name: "Filters" }));
  fireEvent.click(screen.getByRole("combobox", { name: "Native language" }));
  expect(screen.getAllByRole("option").map(option => option.textContent)).toEqual(["Any", "English", "Hebrew"]);
  fireEvent.click(screen.getByRole("option", { name: "Hebrew" }));
  expect(screen.getByRole("combobox", { name: "Native language" })).toHaveTextContent("Hebrew");
  fireEvent.click(screen.getByRole("button", { name: "Apply filters" }));
  await waitFor(() => expect(catalog.list).toHaveBeenLastCalledWith(expect.anything(), { search: "", filters: { language: "he" }, cursor: null }, expect.any(AbortSignal)));
});

test("catalogs without filters offer search, not filter controls", async () => {
  const catalog = client({ describe: vi.fn(async () => ({ ...descriptor, filters: [] })) });
  render(<Harness catalog={catalog} />); await open();
  expect(screen.queryByRole("button", { name: /Filters/ })).not.toBeInTheDocument();
  fireEvent.change(screen.getByRole("searchbox"), { target: { value: "riv" } });
  fireEvent.click(screen.getByRole("button", { name: "Search" }));
  await waitFor(() => expect(catalog.list).toHaveBeenLastCalledWith(expect.anything(), { search: "riv", filters: {}, cursor: null }, expect.any(AbortSignal)));
});

test("the chosen voice summary omits empty details and MiniMax voice types", async () => {
  const { unmount } = render(<Harness catalog={client({ get: async () => river })} initial="voice-2" />);
  const plain = await screen.findByRole("button", { name: "Voice: River" });
  expect(plain.querySelectorAll("[data-voice-summary-details]")).toHaveLength(0);
  unmount();
  const minimax = { id: "narrator", name: "Narrator", attributes: [{ key: "type", label: "Voice type", value: "system" }] };
  render(<Harness catalog={client({ get: async () => minimax })} provider="minimax" initial="narrator" />);
  const trigger = await screen.findByRole("button", { name: "Voice: Narrator" });
  expect(trigger).not.toHaveTextContent("system");
});

test("Mistral preserves a saved preset and suggests voices in the conversation language", async () => {
  const catalog = client({ get: vi.fn(async () => ({id: "voice_447", name: "Margaret", attributes: [{key: "language", label: "Language", value: "en-US"}]})) });
  render(<VoiceField provider="mistral" model="voxtral-mini-tts-3-0" client={catalog} capability="text_to_speech" languages={["fr-CA"]} value="voice_447" path={["options", "voice"]} onChange={vi.fn()} />);
  await screen.findByText(/voice language.*en-US.*conversation/i);
  fireEvent.click(screen.getByRole("button", {name: "Voice: Margaret"}));
  await waitFor(() => expect(catalog.list).toHaveBeenCalledWith(expect.anything(), expect.objectContaining({filters: {language: "fr"}}), expect.anything()));
});

test("refreshes the selected cached catalog without changing the saved voice", async () => {
  const refresh = vi.fn(async () => "queued" as const);
  const catalog = client({refresh, describe: async () => ({ ...descriptor, cached: true })});
  render(<Harness catalog={catalog} />);
  await open();
  fireEvent.click(screen.getByRole("button", { name: "Refresh voices" }));
  expect(refresh).toHaveBeenCalledTimes(1);
  expect(await screen.findByText("Voice refresh queued")).toBeVisible();
  expect(screen.getByTestId("value")).toHaveTextContent("voice-1");
});

test("the picker view stages a voice and submits search without a catalog client", () => {
  const changeQuery = vi.fn();
  const select = vi.fn();
  render(<VoicePickerView current={skylar} onSelect={select} onClose={vi.fn()} onReturnFocus={vi.fn()}
    descriptor={{ providerName: "Demo", modelName: "Speech", search: true, filters: [] }}
    query={{ search: "", filters: {}, cursor: null }} page={{ voices: [skylar, river], nextCursor: null }}
    loading={false} error={false} refreshing={false} refreshMessage="" onQuery={changeQuery} onRetry={vi.fn()} />);
  fireEvent.click(screen.getByRole("radio", { name: /River/ }));
  expect(select).not.toHaveBeenCalled();
  fireEvent.change(screen.getByRole("searchbox"), { target: { value: "Sky" } });
  fireEvent.click(screen.getByRole("button", { name: "Search" }));
  expect(changeQuery).toHaveBeenCalledWith({ search: "Sky", filters: {}, cursor: null });
  fireEvent.click(screen.getByRole("button", { name: "Use voice" }));
  expect(select).toHaveBeenCalledWith(river.id, river);
});

test("refresh completion reloads the newest applied search", async () => {
  let complete!: (result: "queued") => void;
  const catalog = client({
    refresh: () => new Promise(resolve => { complete = resolve; }),
    describe: async () => ({ ...descriptor, cached: true }),
  });
  render(<Harness catalog={catalog} />);
  await open();
  fireEvent.click(screen.getByRole("button", { name: "Refresh voices" }));
  fireEvent.change(screen.getByRole("searchbox"), { target: { value: "River" } });
  fireEvent.click(screen.getByRole("button", { name: "Apply filters" }));
  await screen.findByText("Results updated");
  complete("queued");
  await waitFor(() => expect(catalog.list).toHaveBeenCalledTimes(3));
  expect(catalog.list).toHaveBeenLastCalledWith(expect.anything(), { search: "River", filters: {}, cursor: null }, expect.any(AbortSignal));
});
