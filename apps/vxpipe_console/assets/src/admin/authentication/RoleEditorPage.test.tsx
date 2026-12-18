import { cleanup, fireEvent, render, screen } from "@testing-library/react";
import { afterEach, expect, test, vi } from "vitest";
import { RoleEditorPage } from "./RoleEditorPage";
import { roles } from "./fixtures";
import type { SaveResult } from "./types";

afterEach(cleanup);

test("only one deletion can be in flight and failure allows retry", async () => {
  let finish!: (result: SaveResult) => void;
  const onDelete = vi.fn(() => new Promise<SaveResult>(resolve => { finish = resolve; }));
  render(<RoleEditorPage role={roles[2]} onSave={vi.fn()} onDelete={onDelete} onNavigate={vi.fn()} />);
  fireEvent.click(screen.getByRole("button", { name: "Delete role" }));
  const confirm = screen.getByRole("button", { name: "Confirm delete" });
  fireEvent.click(confirm);
  fireEvent.click(confirm);
  expect(onDelete).toHaveBeenCalledTimes(1);
  expect(screen.getByRole("button", { name: "Save role" })).toBeDisabled();
  finish({ error: "Reassign users first." });
  expect(await screen.findByText("Reassign users first.")).toBeVisible();
  expect(confirm).toBeEnabled();
});
