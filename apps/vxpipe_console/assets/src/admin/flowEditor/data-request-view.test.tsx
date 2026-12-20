import { cleanup, fireEvent, render, screen } from "@testing-library/react";
import { afterEach, expect, test, vi } from "vitest";
import { DataRequestEditorView } from "./data-request-editor";

afterEach(cleanup);

test("unavailable transfer selections can be cleared before saving a request", () => {
  const onTransfer = vi.fn();
  render(<DataRequestEditorView saved busy={false} webhooks validUrl valid={false} stale writable={false}
    fields={[]} readable={["info"]} choices={[{ value: "old", label: "Desk", unavailable: true }]}
    draft={{ url: "https://example.org/hook", timeout: "120", retries: "1", automatic: false, field: "", transfers: ["old"] }}
    onTransfer={onTransfer} onUrl={vi.fn()} onField={vi.fn()} onTimeout={vi.fn()} onRetries={vi.fn()} onAutomatic={vi.fn()}
    submit={vi.fn()} onClose={vi.fn()} />);
  expect(screen.getByRole("button", { name: "Save tool" })).toBeDisabled();
  fireEvent.click(screen.getByRole("checkbox", { name: "Desk (unavailable)" }));
  expect(onTransfer).toHaveBeenCalledWith("old", false);
});

test("the agent can explain an automatic retry, and zero retries disables that choice", () => {
  const onAutomatic = vi.fn();
  const props = {
    saved: true, busy: false, webhooks: true, validUrl: true, valid: true, stale: false, writable: false,
    fields: [], readable: ["info"], choices: [],
    draft: { url: "https://example.org/hook", timeout: "20", retries: "2", automatic: true, field: "", transfers: [] },
    onTransfer: vi.fn(), onUrl: vi.fn(), onField: vi.fn(), onTimeout: vi.fn(), onRetries: vi.fn(), onAutomatic,
    submit: vi.fn(), onClose: vi.fn(),
  };
  const { rerender } = render(<DataRequestEditorView {...props} />);
  const option = screen.getByRole("checkbox", { name: "Retry automatically after a timeout" });
  expect(option).toBeChecked();
  expect(option).toHaveAccessibleDescription(/agent.*caller/i);
  fireEvent.click(option);
  expect(onAutomatic).toHaveBeenCalledWith(false);
  rerender(<DataRequestEditorView {...props} draft={{ ...props.draft, retries: "0" }} />);
  expect(option).toBeDisabled();
  expect(option).not.toBeChecked();
  expect(option).toHaveAccessibleDescription(/no retries/i);
});
