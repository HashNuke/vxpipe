import { cleanup, fireEvent, render, screen } from "@testing-library/react";
import { afterEach, expect, test, vi } from "vitest";
import { CapabilityFieldsView } from "./capability-fields";

afterEach(cleanup);

test("model retry and loading feedback are independent of catalogue requests", () => {
  const retryLoad = vi.fn();
  const props = { path: ["defaults", "capabilities", "text_to_speech"], provider: "demo",
    providerChoices: [{ value: "demo", label: "Demo" }], model: "", models: [], onProvider: vi.fn(),
    onModel: vi.fn(), retryLoad, voiceLoading: false, modelsLoading: false };
  const { rerender } = render(<CapabilityFieldsView {...props} loadError="Unavailable" />);
  fireEvent.click(screen.getByRole("button", { name: "Retry loading models" }));
  expect(retryLoad).toHaveBeenCalledOnce();
  rerender(<CapabilityFieldsView {...props} modelsLoading voiceLoading />);
  expect(screen.getByRole("status", { name: "Loading voice details" })).toBeVisible();
  expect(screen.queryByRole("alert")).toBeNull();
});
