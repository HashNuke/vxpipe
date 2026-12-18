import { fireEvent, render, screen } from "@testing-library/react";
import { expect, test, vi } from "vitest";
import { CallConsoleView } from "../src/CallConsole.js";
import { createFixtureController } from "../stories/fixtureClient.js";

test("the console view renders a disconnected snapshot and dispatches the supplied call action", () => {
  const snapshot = createFixtureController("ready").getSnapshot();
  const run = vi.fn();
  render(<CallConsoleView snapshot={snapshot} status="Ready"
    action={{ label: "Start call", connected: false, pending: false, run }}
    metrics={() => <p>Projected metrics</p>} />);
  fireEvent.click(screen.getByRole("button", { name: "Start call" }));
  expect(run).toHaveBeenCalledOnce();
  fireEvent.click(screen.getByRole("button", { name: "Metrics" }));
  expect(screen.getByText("Projected metrics")).toBeVisible();
});
