import { cleanup, fireEvent, render, screen } from "@testing-library/react";
import { afterEach, expect, test, vi } from "vitest";
import { VariablesPanelView } from "./variables-panel";

afterEach(cleanup);

test("variable rows delegate opening and removal using the section and variable names", () => {
  const onEdit = vi.fn();
  const onRemove = vi.fn();
  render(<VariablesPanelView sections={[{ key: "person", fields: [{ name: "city", type: "string", required: true }] }]}
    readOnly={false} onEdit={onEdit} onRemove={onRemove} onRemoveSection={vi.fn()} />);
  expect(screen.getByText("string · Required")).toBeVisible();
  const edit = screen.getByRole("button", { name: "Edit person / city" });
  fireEvent.click(edit);
  expect(onEdit).toHaveBeenCalledWith({ kind: "variable", section: "person", name: "city" }, edit);
  fireEvent.click(screen.getByRole("button", { name: "Remove person / city" }));
  expect(onRemove).toHaveBeenCalledWith("person", "city");
});
