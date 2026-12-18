import { cleanup, fireEvent, render, screen } from "@testing-library/react";
import { afterEach, expect, test, vi } from "vitest";
import { CallConnectionPanelView } from "./call-connection-panel";

afterEach(cleanup);

test("outgoing connection settings delegate clearing the ring timeout", () => {
  const change = vi.fn();
  render(<CallConnectionPanelView fields={{ name: "Caller", handler: "Agent", connection: "Phone",
    opening: "Welcome", keypad: null, ring: { timeout: 5000, disabled: false, onChange: change } }} />);
  const input = screen.getByRole("spinbutton");
  expect(input).toHaveValue(5);
  fireEvent.change(input, { target: { value: "" } });
  expect(change).toHaveBeenCalledWith(undefined);
});

test("missing entry offers recovery without mounted controls", () => {
  render(<CallConnectionPanelView />);
  expect(screen.getByText(/Restore it in the flow JSON/)).toBeVisible();
});
