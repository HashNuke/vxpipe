import { cleanup, fireEvent, render, screen } from "@testing-library/react";
import { afterEach, expect, test, vi } from "vitest";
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
