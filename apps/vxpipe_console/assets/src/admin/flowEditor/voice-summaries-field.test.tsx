import { VoiceFieldView } from "./voice-field-view";
import { useState } from "react";
import { cleanup, fireEvent, render, screen, waitFor } from "@testing-library/react";
import { afterEach, expect, test, vi } from "vitest";
import { VoiceSummariesContext, VoiceSummariesProvider, type VoiceSummariesState } from "./voice-summary-context";
import { participantVoiceFieldKey } from "./voice-summaries";
import { VoiceField } from "./voice-field";
import type { VoiceCatalogClient } from "../voiceCatalog";

afterEach(cleanup);

const river = { id: "river", name: "River", attributes: [{ key: "language", label: "Language", value: "English" }],
  provider: "elevenlabs", credential_name: "office" };
const scopeProps = { provider: "elevenlabs", model: "eleven_flash_v2_5", capability: "text_to_speech" as const, credential_name: "office" };
const fieldKey = participantVoiceFieldKey("assistant", "text_to_speech");
const path = ["participants", "assistant", "capabilities", "text_to_speech", "options", "voice"];

function client(overrides: Partial<VoiceCatalogClient> = {}): VoiceCatalogClient {
  return {
    describe: vi.fn(async () => ({ providerName: "ElevenLabs", modelName: "Flash", search: true, filters: [] })),
    get: vi.fn(async () => river),
    list: vi.fn(async () => ({ voices: [river], nextCursor: null })),
    ...overrides,
  };
}

function state(overrides: Partial<VoiceSummariesState> = {}): VoiceSummariesState {
  return { status: "ready", summaries: {}, ...overrides };
}

function Harness({ catalog, summaries, initial = "river" }: { catalog: VoiceCatalogClient; summaries: VoiceSummariesState; initial?: string }) {
  const [value, onChange] = useState(initial);
  return <VoiceSummariesContext value={summaries}>
    <VoiceField client={catalog} {...scopeProps} path={path} value={value} onChange={onChange} />
    <output data-testid="value">{value}</output>
  </VoiceSummariesContext>;
}

test("a skeleton shows until the summary arrives and never the raw voice id", async () => {
  const pending: VoiceSummariesState = { status: "loading", summaries: {} };
  const catalog = client({ get: vi.fn(async () => river) });
  const view = render(<Harness catalog={catalog} summaries={pending} initial="river" />);
  expect(screen.getByRole("button", { name: "Voice: Loading voice details…" })).toBeInTheDocument();
  expect(screen.getByRole("button")).not.toHaveTextContent("river");
  expect(catalog.get).not.toHaveBeenCalled();
  view.rerender(<Harness catalog={catalog} summaries={state({ summaries: { [fieldKey]: river } })} initial="river" />);
  expect(await screen.findByRole("button", { name: "Voice: River" })).toBeVisible();
  await new Promise((resolve) => setTimeout(resolve, 20));
  expect(catalog.get).not.toHaveBeenCalled();
});

test("a matching summary is used directly with no per-field lookup", async () => {
  const catalog = client({ get: vi.fn(async () => ({ ...river, name: "Wrong" })) });
  render(<Harness catalog={catalog} summaries={state({ summaries: { [fieldKey]: river } })} />);
  expect(await screen.findByRole("button", { name: "Voice: River" })).toBeVisible();
  await waitFor(() => expect(screen.getByRole("button", { name: "Voice: River" })).toHaveTextContent("English"));
  expect(catalog.get).not.toHaveBeenCalled();
  expect(screen.getByRole("button")).not.toHaveTextContent("river");
});

test("a summary mismatch never triggers a per-field lookup", async () => {
  const catalog = client({ get: vi.fn(async () => river) });
  render(<Harness catalog={catalog} summaries={state({ summaries: { [fieldKey]: { ...river, id: "stale", name: "Stale" } } })} />);
  expect(await screen.findByRole("button", { name: "Voice: Voice name unavailable" })).toBeVisible();
  await new Promise((resolve) => setTimeout(resolve, 20));
  expect(catalog.get).not.toHaveBeenCalled();
});

test("a provider or credential mismatch never triggers a per-field lookup", async () => {
  const catalog = client({ get: vi.fn(async () => river) });
  render(<Harness catalog={catalog} summaries={state({ summaries: { [fieldKey]: { ...river, provider: "rime" } } })} />);
  expect(await screen.findByRole("button", { name: "Voice: Voice name unavailable" })).toBeVisible();
  await new Promise((resolve) => setTimeout(resolve, 20));
  expect(catalog.get).not.toHaveBeenCalled();
});

test("a null entry never triggers a per-field lookup and never shows the raw id", async () => {
  const catalog = client({ get: vi.fn(async () => river) });
  render(<Harness catalog={catalog} summaries={state({ summaries: { [fieldKey]: null } })} initial="voice-9" />);
  expect(await screen.findByRole("button", { name: "Voice: Voice name unavailable" })).toBeVisible();
  expect(screen.getByRole("button")).not.toHaveTextContent("voice-9");
  await new Promise((resolve) => setTimeout(resolve, 20));
  expect(catalog.get).not.toHaveBeenCalled();
});

test("a picked voice is used directly with no lookup", async () => {
  const ocean = { id: "ocean", name: "Ocean", attributes: [] };
  const catalog = client({ list: vi.fn(async () => ({ voices: [river, ocean], nextCursor: null })) });
  render(<Harness catalog={catalog} summaries={state({ summaries: { [fieldKey]: river } })} />);
  fireEvent.click(await screen.findByRole("button", { name: "Voice: River" }));
  fireEvent.click(await screen.findByRole("radio", { name: /Ocean/ }));
  fireEvent.click(screen.getByRole("button", { name: "Use voice" }));
  expect(await screen.findByRole("button", { name: "Voice: Ocean" })).toBeVisible();
  expect(screen.getByTestId("value")).toHaveTextContent("ocean");
  expect(catalog.get).not.toHaveBeenCalled();
});

test("an unavailable saved voice never shows its raw id", async () => {
  const catalog = client({ get: vi.fn(async () => null) });
  render(<Harness catalog={catalog} summaries={state()} initial="private-voice" />);
  expect(await screen.findByText("Choose another voice from this catalog.")).toBeVisible();
  expect(screen.getByRole("button", { name: "Voice: Voice name unavailable" })).toBeVisible();
  expect(screen.getByRole("button")).not.toHaveTextContent("private-voice");
  expect(catalog.get).not.toHaveBeenCalled();
});

test("a new flow resolves its configured voice without requesting a saved-flow batch", async () => {
  const catalog = client();
  const fetch = vi.fn();
  render(<VoiceSummariesProvider tenant="demo" fetchImpl={fetch}>
    <VoiceField client={catalog} {...scopeProps} path={path} value="river" onChange={vi.fn()} />
  </VoiceSummariesProvider>);
  expect(await screen.findByRole("button", {name: "Voice: River"})).toBeVisible();
  expect(fetch).not.toHaveBeenCalled();
});

test("an earlier matching field cannot override the new flow’s batch or skeleton", async () => {
  const catalog = client();
  const view = render(<Harness catalog={catalog} summaries={state({summaries: {[fieldKey]: river}})} />);
  expect(await screen.findByRole("button", {name: "Voice: River"})).toBeVisible();
  view.unmount();
  const other = render(<Harness catalog={catalog} summaries={{status:"loading",summaries:{}}} />);
  expect(screen.getByRole("button", {name: "Voice: Loading voice details…"})).toBeVisible();
  other.rerender(<Harness catalog={catalog} summaries={state({summaries: {[fieldKey]: {...river,name:"Renamed"}}})} />);
  expect(await screen.findByRole("button", {name: "Voice: Renamed"})).toBeVisible();
});

test("a batch error never triggers per-field lookups and offers a safe batch retry", async () => {
  const get = vi.fn(async () => river);
  const retry = vi.fn();
  const catalog = client({ get });
  render(<Harness catalog={catalog} summaries={{ status: "error", summaries: {}, retry }} initial="river" />);
  expect(await screen.findByRole("button", { name: "Voice: Voice name unavailable" })).toBeVisible();
  await new Promise((resolve) => setTimeout(resolve, 20));
  expect(get).not.toHaveBeenCalled();
  const retryButton = await screen.findByRole("button", { name: "Retry voice summaries" });
  expect(retryButton).toBeVisible();
  expect(screen.queryByText(/private|river/i, { selector: "p" })).toBeNull();
  retryButton.click();
  expect(retry).toHaveBeenCalledTimes(1);
  expect(get).not.toHaveBeenCalled();
});

test("an initial idle batch never triggers a per-field lookup", async () => {
  const get = vi.fn(async () => river);
  const catalog = client({ get });
  render(<Harness catalog={catalog} summaries={{ status: "idle", summaries: {} }} initial="river" />);
  expect(await screen.findByRole("button", { name: /Loading voice details/ })).toBeVisible();
  await new Promise((resolve) => setTimeout(resolve, 20));
  expect(get).not.toHaveBeenCalled();
});

test("a picked voice is retained across a tab remount with no extra lookup", async () => {
  const ocean = { id: "ocean", name: "Ocean", attributes: [] };
  const get = vi.fn(async () => river);
  const catalog = client({ get, list: vi.fn(async () => ({ voices: [river, ocean], nextCursor: null })) });
  const view = render(<Harness catalog={catalog} summaries={state({ summaries: { [fieldKey]: river } })} />);
  fireEvent.click(await screen.findByRole("button", { name: "Voice: River" }));
  fireEvent.click(await screen.findByRole("radio", { name: /Ocean/ }));
  fireEvent.click(screen.getByRole("button", { name: "Use voice" }));
  expect(await screen.findByRole("button", { name: "Voice: Ocean" })).toBeVisible();
  expect(get).not.toHaveBeenCalled();
  view.unmount();
  render(<Harness catalog={catalog} summaries={state({ summaries: { [fieldKey]: river } })} initial="ocean" />);
  expect(await screen.findByRole("button", { name: "Voice: Ocean" })).toBeVisible();
  await new Promise((resolve) => setTimeout(resolve, 20));
  expect(get).not.toHaveBeenCalled();
});

test("the field view presents a failed summary and delegates retry without a client", () => {
  const retry = vi.fn();
  render(<VoiceFieldView path={["voice"]} name="Voice name unavailable" hasValue unavailable loading={false}
    failure={{ kind: "summary", retry }} renderPicker={() => null} />);
  expect(screen.getByRole("button", { name: "Voice: Voice name unavailable" })).toHaveTextContent("Change");
  fireEvent.click(screen.getByRole("button", { name: "Retry voice summaries" }));
  expect(retry).toHaveBeenCalledOnce();
  expect(screen.queryByText("Choose another voice from this catalog.")).toBeNull();
});
