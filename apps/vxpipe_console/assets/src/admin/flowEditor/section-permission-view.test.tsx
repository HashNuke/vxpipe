import { cleanup, fireEvent, render, screen } from "@testing-library/react";
import { afterEach, expect, test, vi } from "vitest";
import { SectionPermissionMatrixView } from "./section-permission-matrix";

afterEach(cleanup);

test("a missing section can only have its old access cleared", async () => {
  const change = vi.fn();
  render(<SectionPermissionMatrixView readOnly={false} agents={[{ key: "agent", label: "Access" }]}
    rows={[{ section: "old", missing: true, cells: [{ key: "agent", name: "Desk", access: "read", change }] }]} />);
  fireEvent.keyDown(screen.getByRole("combobox", { name: "old access for Desk" }), { key: "ArrowDown" });
  expect(await screen.findByRole("option", { name: "Read and write" })).toHaveAttribute("aria-disabled", "true");
  fireEvent.click(screen.getByRole("option", { name: "No access" }));
  expect(change).toHaveBeenCalledWith("");
});
