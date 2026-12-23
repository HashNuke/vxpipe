import { cleanup, render, screen } from "@testing-library/react";
import { ReactFlowProvider } from "@xyflow/react";
import { afterEach, expect, test } from "vitest";
import { FlowNode } from "./flow-node";
import { canvasGraph } from "./flow-layout";
import { editorFixture } from "./editorFixtures";

afterEach(cleanup);

test.each([0, 1, 5])("agent card displays %i variables with a compact name-only heading", (variableCount) => {
  const node = canvasGraph(editorFixture).nodes.find((node) => node.id === "intake")!;
  render(<ReactFlowProvider><FlowNode data={{ ...node.data, variableCount }} /></ReactFlowProvider>);
  expect(screen.getByText("intake")).toBeInTheDocument();
  expect(screen.getByText(`${variableCount} ${variableCount === 1 ? "variable" : "variables"}`)).toHaveAttribute("title", "Variables this agent can write");
  expect(screen.queryByText(/Help the caller/)).not.toBeInTheDocument();
  expect(screen.getByText("2 tools")).toBeInTheDocument();
});

test("the Entry card lists the primary phone before its single fallback", () => {
  const entry = canvasGraph(editorFixture).nodes.find(node => node.id === "$entry")!;
  const route = { primary: "Librarian · 20s", fallback: "Backup librarian · 15s" };
  render(<ReactFlowProvider><FlowNode data={{ ...entry.data, route }} /></ReactFlowProvider>);
  expect(screen.getAllByRole("term").map(term => term.textContent)).toEqual(["First", "If unanswered"]);
  expect(screen.getAllByRole("definition").map(item => item.textContent)).toEqual([route.primary, route.fallback]);
});
