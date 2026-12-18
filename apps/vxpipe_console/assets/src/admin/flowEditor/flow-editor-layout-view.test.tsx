import { cleanup, fireEvent, render, screen } from "@testing-library/react";
import { afterEach, expect, test, vi } from "vitest";
import { FlowEditorLayoutView } from "./flow-editor-layout";

afterEach(() => { cleanup(); vi.unstubAllGlobals(); });

test("the mobile layout opens the inspector when the projected canvas selects an edge", () => {
  vi.stubGlobal("innerWidth", 390);
  const onSelectEdge = vi.fn();
  render(<FlowEditorLayoutView inspector="Edge details" inspectorTitle="Connection" onSelectEdge={onSelectEdge}
    onSelectNode={vi.fn()} renderHeader={() => null}
    renderCanvas={({ onSelectEdge }) => <button onClick={() => onSelectEdge("transfer")}>Select</button>} />);
  fireEvent.click(screen.getByText("Select"));
  expect(onSelectEdge).toHaveBeenCalledWith("transfer");
  expect(screen.getByRole("dialog", { name: "Connection" })).toBeVisible();
});
