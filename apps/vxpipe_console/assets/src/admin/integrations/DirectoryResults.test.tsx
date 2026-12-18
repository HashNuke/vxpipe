import { cleanup, fireEvent, render, screen } from "@testing-library/react";
import { afterEach, expect, test, vi } from "vitest";
import { DirectoryResults } from "./DirectoryResults";

afterEach(cleanup);

test("failed pagination keeps the rows visible with actions disabled until retry", () => {
  const retry = vi.fn();
  const edit = vi.fn();
  const item = {
    id: "google", name: "Google", provider: "google" as const, capabilities: [], summary: "",
    connections: [{ name: "primary", connected: true, edit }], mcpConnections: [],
  };
  const props = { items: [item], sectionName: "Connected integrations", connected: true,
    onRetry: retry, selectCursor: vi.fn() };
  const { rerender } = render(<DirectoryResults {...props} status="error" />);
  expect(screen.getByRole("alert")).toHaveTextContent("Your current results are still shown.");
  expect(screen.getByRole("button", { name: "Edit Google" })).toBeDisabled();
  fireEvent.click(screen.getByRole("button", { name: "Retry page" }));
  expect(retry).toHaveBeenCalledOnce();
  rerender(<DirectoryResults {...props} status="ready" />);
  fireEvent.click(screen.getByRole("button", { name: "Edit Google" }));
  expect(edit).toHaveBeenCalledOnce();
});
