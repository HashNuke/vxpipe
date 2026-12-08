import { act, cleanup, fireEvent, render, screen, waitFor } from "@testing-library/react";
import { afterEach, expect, test, vi } from "vitest";
import { DiagnosticsSettingsFixture } from "./DiagnosticsSettingsFixture";
import { DiagnosticsSettingsControl, normalizeDiagnosticsSettings } from "./DiagnosticsSettingsControl";

afterEach(cleanup);

test("renders benchmarking above the MorseCode opt-in without saving on toggle", () => {
  const onChange = vi.fn();
  render(<DiagnosticsSettingsControl enabled={false} morseProviderEnabled={false} onChange={onChange} />);
  const boxes = screen.getAllByRole("checkbox");
  expect(boxes.map(box => box.getAttribute("aria-label") ?? box.parentElement?.textContent)).not.toHaveLength(0);
  const benchmark = screen.getByRole("checkbox", { name: "Benchmark using Silero VAD" });
  const morse = screen.getByRole("checkbox", { name: "Enable MorseCode provider" });
  expect(benchmark.compareDocumentPosition(morse) & Node.DOCUMENT_POSITION_FOLLOWING).toBeTruthy();
  fireEvent.click(benchmark);
  expect(onChange).toHaveBeenCalledWith({ enabled: true, morseProviderEnabled: false });
  fireEvent.click(morse);
  expect(onChange).toHaveBeenCalledWith({ enabled: false, morseProviderEnabled: true });
});

test("disabled controls ignore edits until reload", () => {
  const onChange = vi.fn();
  render(<DiagnosticsSettingsControl enabled={false} morseProviderEnabled={false} disabled onChange={onChange} />);
  expect(screen.getByRole("checkbox", { name: "Benchmark using Silero VAD" })).toBeDisabled();
  expect(screen.getByRole("checkbox", { name: "Enable MorseCode provider" })).toBeDisabled();
});

test("missing Morse opt-ins default to off while malformed payloads are rejected", () => {
  expect(normalizeDiagnosticsSettings({ enabled: true, revision: 2 })).toEqual({
    enabled: true,
    morse_provider_enabled: false,
    revision: 2,
  });
  expect(() => normalizeDiagnosticsSettings({ enabled: true, morse_provider_enabled: "yes", revision: 2 })).toThrow();
  expect(() => normalizeDiagnosticsSettings({ revision: 2 })).toThrow();
});

test("the conflict story reloads the other operator's saved revision before retrying", async () => {
  render(<DiagnosticsSettingsFixture scenario="conflict" />);
  fireEvent.click(await screen.findByRole("checkbox", { name: "Enable MorseCode provider" }));
  expect(screen.getByRole("checkbox", { name: "Enable MorseCode provider" })).toBeChecked();
  fireEvent.click(screen.getByRole("button", { name: "Save changes" }));
  expect(await screen.findByRole("alert")).toHaveTextContent("changed elsewhere");
  expect(screen.getByRole("checkbox", { name: "Enable MorseCode provider" })).toBeDisabled();
  fireEvent.click(screen.getByRole("button", { name: "Reload diagnostics settings" }));
  await waitFor(() => expect(screen.getByRole("checkbox", { name: "Enable MorseCode provider" })).toBeEnabled());
  expect(screen.getByRole("checkbox", { name: "Benchmark using Silero VAD" })).toBeChecked();
  fireEvent.click(screen.getByRole("checkbox", { name: "Benchmark using Silero VAD" }));
  fireEvent.click(screen.getByRole("button", { name: "Save changes" }));
  await waitFor(() => expect(screen.getByRole("checkbox", { name: "Benchmark using Silero VAD" })).not.toBeChecked());
  expect(screen.queryByRole("alert")).not.toBeInTheDocument();
});

test("a successful save confirms with a dismissing toast instead of inline page text", async () => {
  vi.useFakeTimers();
  const view = render(<DiagnosticsSettingsFixture />);
  try {
    await act(async () => {});
    fireEvent.click(screen.getByRole("checkbox", { name: "Benchmark using Silero VAD" }));
    fireEvent.click(screen.getByRole("button", { name: "Save changes" }));
    await act(async () => {});
    expect(screen.getByLabelText("Notification")).toHaveTextContent("Diagnostics setting saved.");
    await act(async () => { await vi.advanceTimersByTimeAsync(6000); });
    expect(screen.queryByText("Diagnostics setting saved.")).not.toBeInTheDocument();
  } finally { view.unmount(); vi.useRealTimers(); }
});

test("a failed save preserves the draft and allows retry after reload", async () => {
  render(<DiagnosticsSettingsFixture behavior="failure" />);
  fireEvent.click(await screen.findByRole("checkbox", { name: "Benchmark using Silero VAD" }));
  fireEvent.click(screen.getByRole("button", { name: "Save changes" }));
  await screen.findByRole("alert");
  expect(screen.getByRole("checkbox", { name: "Benchmark using Silero VAD" })).toBeChecked();
  expect(screen.getByRole("checkbox", { name: "Benchmark using Silero VAD" })).toBeDisabled();
  fireEvent.click(screen.getByRole("button", { name: "Reload diagnostics settings" }));
  await waitFor(() => expect(screen.getByRole("checkbox", { name: "Benchmark using Silero VAD" })).not.toBeChecked());
});
