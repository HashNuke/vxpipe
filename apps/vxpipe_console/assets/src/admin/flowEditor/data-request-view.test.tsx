import { cleanup, fireEvent, render, screen } from "@testing-library/react";
import { afterEach, expect, test, vi } from "vitest";
import { DataRequestEditorView } from "./data-request-editor";

afterEach(cleanup);

test("unavailable transfer selections can be cleared before saving a request", () => {
  const onTransfer = vi.fn();
  render(<DataRequestEditorView saved busy={false} webhooks validUrl valid={false} stale writable={false}
    fields={[]} readable={["info"]} choices={[{ value: "old", label: "Desk", unavailable: true }]}
    draft={{ url: "https://example.org/hook", timeout: "120", retries: "1", field: "", transfers: ["old"] }}
    onTransfer={onTransfer} onUrl={vi.fn()} onField={vi.fn()} onTimeout={vi.fn()} onRetries={vi.fn()}
    submit={vi.fn()} onClose={vi.fn()} />);
  expect(screen.getByRole("button", { name: "Save tool" })).toBeDisabled();
  fireEvent.click(screen.getByRole("checkbox", { name: "Desk (unavailable)" }));
  expect(onTransfer).toHaveBeenCalledWith("old", false);
});
