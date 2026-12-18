import { cleanup, fireEvent, render, screen } from "@testing-library/react";
import { afterEach, expect, test, vi } from "vitest";
import { EditToolModalView } from "./edit-tool-modal";
import { TransferToolEditorView } from "./transfer-tool-editor";

afterEach(cleanup);

test("a removed tool cannot be saved", () => {
  render(<EditToolModalView description="Former" path={["tool"]} readOnly={false} canSave={false}
    mode="blocking" onMode={vi.fn()} submit={vi.fn()} onClose={vi.fn()} />);
  expect(screen.getByRole("button", { name: "Save tool" })).toBeDisabled();
});

test("transfer badges display participant names but delegate removal by key", () => {
  const onToggle = vi.fn();
  render(<TransferToolEditorView editing selected={[{ key: "a", name: "Desk" }]} eligible={[]}
    onToggle={onToggle} save={vi.fn()} onClose={vi.fn()} />);
  fireEvent.click(screen.getByRole("button", { name: "Remove destination Desk" }));
  expect(onToggle).toHaveBeenCalledWith("a");
});
