import { cleanup, fireEvent, render, screen } from "@testing-library/react";
import { afterEach, expect, test, vi } from "vitest";
import { FlowCanvasView } from "./flow-canvas";

vi.mock("@xyflow/react", () => ({
  Background: () => null, Controls: () => null,
  ReactFlow: ({ onConnect, onPaneClick }: {
    onConnect: (edge: { source: string; target: string }) => void; onPaneClick: () => void;
  }) => <><button onClick={() => onConnect({ source: "agent", target: "desk" })}>Link</button>
    <button onClick={onPaneClick}>Clear</button></>,
}));
vi.mock("./flow-node", () => ({ FlowNode: () => null }));

afterEach(cleanup);

test("canvas respects projected connection eligibility and clears the active node", () => {
  const onConnect = vi.fn();
  const onSelectNode = vi.fn();
  const props = { graph: { nodes: [], edges: [] }, onConnect, onSelectNode, onSelectEdge: vi.fn() };
  const { rerender } = render(<FlowCanvasView {...props} canConnect={() => false} />);
  fireEvent.click(screen.getByText("Link"));
  expect(onConnect).not.toHaveBeenCalled();
  rerender(<FlowCanvasView {...props} canConnect={() => true} />);
  fireEvent.click(screen.getByText("Link"));
  expect(onConnect).toHaveBeenCalledWith("agent", "desk");
  fireEvent.click(screen.getByText("Clear"));
  expect(onSelectNode).toHaveBeenCalledWith(null);
});
