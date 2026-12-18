import { cleanup, fireEvent, render, screen } from "@testing-library/react";
import { afterEach, expect, test, vi } from "vitest";
import { WaitSoundsPanelView } from "./wait-sounds-panel";

afterEach(cleanup);

test("read-only callers can preview the default sound without editing", () => {
  const onPreview = vi.fn();
  render(<WaitSoundsPanelView readOnly rows={[{
    slot: "call_setup", label: "Call setup", value: undefined, ring: true, active: false, onPreview,
    preview: { state: "idle", progress: 0, hasDuration: false }, onEdit: vi.fn(), onChange: vi.fn(),
  }]} />);
  expect(screen.getByRole("combobox")).toBeDisabled();
  fireEvent.click(screen.getByRole("button", { name: "Play Call setup audio" }));
  expect(onPreview).toHaveBeenCalledOnce();
});
