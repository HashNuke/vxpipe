import { cleanup, fireEvent, render, screen } from "@testing-library/react";
import { afterEach, expect, test, vi } from "vitest";
import { AgentInspectorView } from "./agent-inspector";

afterEach(cleanup);

test("agent inspector projects issue totals and delegates tab changes", () => {
  const onTabChange = vi.fn();
  render(<AgentInspectorView active="prompt" counts={{ tools: 1 }} nameField="Name" onTabChange={onTabChange}
    panels={{ prompt: "Instructions", voice: "Models", variables: "Fields", tools: "Catalogue",
      presence: "Audio", guardrails: "Checks", transfers: "Destinations" }} />);
  expect(screen.getByText("Instructions")).toBeVisible();
  const tab = screen.getByRole("tab", { name: /Tools/ });
  expect(tab).toHaveAttribute("aria-description", "1 issue");
  fireEvent.mouseDown(tab, { button: 0 });
  expect(onTabChange).toHaveBeenCalledWith("tools");
});
