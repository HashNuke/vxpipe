import { composeStories } from "@storybook/react-vite";
import { cleanup, fireEvent, render, screen } from "@testing-library/react";
import { afterEach, expect, test, vi } from "vitest";
import type { FlowCanvasProps } from "./flow-canvas";
import * as stories from "./components.stories";

vi.mock("./flow-canvas", () => ({
  FlowCanvas: ({ onSelectNode }: FlowCanvasProps) => <button onClick={() => onSelectNode("intake")}>Select intake</button>,
}));
const { CanvasShell, CanvasIssues } = composeStories(stories);
afterEach(cleanup);

test("canvas shell switches between production call settings and participant controls", () => {
  render(<CanvasShell />);
  expect(screen.getByRole("button", { name: "v2 · Unpublished changes" })).toBeVisible();
  expect(screen.getByRole("combobox", { name: "Incoming connection" })).toBeVisible();
  fireEvent.click(screen.getByRole("button", { name: "Select intake" }));
  expect(screen.getByRole("textbox", { name: "Prompt" })).toBeVisible();
});

test("canvas issue counts lead to the underlying validation problems", () => {
  render(<CanvasIssues />);
  expect(screen.getByRole("button", { name: "v2 · Unpublished changes" })).toBeVisible();
  expect(screen.getByRole("button", { name: "Call settings" })).toHaveAttribute("aria-description", "1 issue");
  fireEvent.click(screen.getByRole("button", { name: "3 issues" }));
  expect(screen.getByRole("dialog", { name: "Flow issues" })).toBeVisible();
});
