import { cleanup, fireEvent, render, screen } from "@testing-library/react";
import { afterEach, expect, test, vi } from "vitest";
import { EditorPageState } from "./editor-page-state";
afterEach(cleanup);
test("loading shows a page status without authoring actions", () => {
  render(<EditorPageState status="loading" backHref="/flows" onRetry={vi.fn()} />);
  expect(screen.getByRole("status")).toHaveTextContent("Loading flow editor");
  expect(screen.queryByRole("button", { name: "More actions" })).not.toBeInTheDocument();
});
test.each(["flow", "catalog"] as const)("a %s load failure offers page retry", (resource) => {
  const retry = vi.fn(); render(<EditorPageState status="error" resource={resource} backHref="/flows" onRetry={retry} />);
  expect(screen.getByRole("heading", { name: resource === "flow" ? "Flow unavailable" : "Model catalog unavailable" })).toBeVisible();
  fireEvent.click(screen.getByRole("button", { name: "Retry" })); expect(retry).toHaveBeenCalledOnce();
  expect(screen.queryByLabelText("Notification")).not.toBeInTheDocument();
});
