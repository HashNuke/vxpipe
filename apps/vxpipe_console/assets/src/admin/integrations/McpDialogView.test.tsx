import { cleanup, fireEvent, render, screen } from "@testing-library/react";
import { afterEach, expect, test, vi } from "vitest";
import { McpDialogView } from "./McpDialogView";

afterEach(cleanup);

test("read-only tools support local search and retry without credential actions", () => {
  const retry = vi.fn();
  const props = {
    title: "Tools", scope: { kind: "platform" as const }, inherited: true, onClose: vi.fn(),
    form: <p>Saved connection</p>, busy: false,
  };
  const details = { tools: ["list_events", "find_users"], retry, editing: false };
  const { rerender } = render(<McpDialogView {...props} management={{ ...details, status: "failed" }} />);
  fireEvent.mouseDown(screen.getByRole("tab", { name: "Tools" }), { button: 0 });
  fireEvent.click(screen.getByRole("button", { name: "Retry tools" }));
  expect(retry).toHaveBeenCalledOnce();
  rerender(<McpDialogView {...props} management={{ ...details, status: "ready" }} />);
  fireEvent.change(screen.getByRole("searchbox"), { target: { value: "FIND" } });
  expect(screen.getByText("find_users")).toBeVisible();
  expect(screen.queryByText("list_events")).toBeNull();
  expect(screen.queryByRole("button", { name: /Refresh tools|Disconnect/ })).toBeNull();
});
