import { cleanup, fireEvent, render, screen } from "@testing-library/react";
import { afterEach, expect, test, vi } from "vitest";
import { McpAuthenticationForm } from "./McpAuthenticationForm";

afterEach(cleanup);

test("the saved authentication form shows metadata and offers only supplied actions", () => {
  const edit = vi.fn();
  const submit = vi.fn();
  render(<McpAuthenticationForm
    endpoint="https://mcp.example.test/mcp" selected="bearer" methodLabel="Bearer token"
    managing busy={false} readOnly={false} reconnecting={false}
    onClose={vi.fn()} onSubmit={submit} onEdit={edit} canSubmit
    details={{ status: "ready", fields: ["bearer_token"] }}
  />);
  expect(screen.getByLabelText("Bearer token saved")).toBeVisible();
  expect(screen.queryByLabelText("Bearer token")).toBeNull();
  fireEvent.click(screen.getByRole("button", { name: "Edit authentication" }));
  expect(edit).toHaveBeenCalledOnce();
  fireEvent.click(screen.getByRole("button", { name: "Test connection" }));
  expect(submit).toHaveBeenCalledOnce();
});
