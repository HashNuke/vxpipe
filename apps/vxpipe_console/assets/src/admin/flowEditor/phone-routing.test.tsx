import { useState } from "react";
import { cleanup, fireEvent, render, screen } from "@testing-library/react";
import { afterEach, expect, test, vi } from "vitest";
import { EntryHandlerView, RingDurationField } from "./phone-routing";

afterEach(cleanup);

const handler = { value: "desk", label: "Librarian" };
const backup = { kind: "phone" as const, value: "backup", label: "Backup librarian", seconds: 15 };
const route = {
  number: "+15550001234", seconds: 20, waitSound: "Phone ring",
  alternatives: [backup], fallback: "backup", onFallback: vi.fn(),
};
const props = {
  choices: [handler], handler: "desk", onHandler: vi.fn(), readOnly: false,
  path: ["incoming_call", "handled_by"], phone: route,
};

test("Entry offers one backup and previews each duration without editing either", async () => {
  render(<EntryHandlerView {...props} />);
  expect(screen.getByRole("combobox", { name: "Handled by" })).toHaveTextContent(/^Librarian$/);
  expect(screen.getByText(/20 seconds/)).toBeVisible();
  expect(screen.getByText(/15 seconds/)).toBeVisible();
  expect(screen.getByText(/voicemail/i)).toBeVisible();
  expect(screen.queryByRole("spinbutton")).toBeNull();
  fireEvent.keyDown(screen.getByRole("combobox", { name: "If unanswered" }), { key: "ArrowDown" });
  fireEvent.click(await screen.findByRole("option", { name: "End call" }));
  expect(route.onFallback).toHaveBeenCalledWith("");
});

test("a missing backup stays visible for repair, including on read-only flows", () => {
  render(<EntryHandlerView {...props} readOnly phone={{ ...route, alternatives: [] }} />);
  const field = screen.getByRole("combobox", { name: "If unanswered" });
  expect(field).toHaveTextContent("backup (saved)");
  expect(field).toBeDisabled();
  expect(field).toHaveAttribute("aria-invalid", "true");
  expect(screen.getByText(/choose another backup/i)).toBeVisible();
});

test("ringing belongs to the human and reports milliseconds and the transfer budget", () => {
  const change = vi.fn();
  render(<RingDurationField participantKey="desk" value={20000} transferLimit={10000} onChange={change} />);
  const ring = screen.getByRole("spinbutton", { name: "Ring for" });
  expect(ring).toHaveValue(20);
  expect(screen.getByText(/10 seconds/)).toBeVisible();
  fireEvent.change(ring, { target: { value: "15" } });
  expect(change).toHaveBeenCalledWith(15000);
  expect(screen.queryByText("If unanswered")).toBeNull();
});

test("a removed backup can be replaced without editing the primary", async () => {
  const change = vi.fn();
  render(<EntryHandlerView {...props} phone={{ ...route, fallback: "missing", onFallback: change }} />);
  fireEvent.keyDown(screen.getByRole("combobox", { name: "If unanswered" }), { key: "ArrowDown" });
  fireEvent.click(await screen.findByRole("option", { name: "Backup librarian" }));
  expect(change).toHaveBeenCalledWith("backup");
  expect(props.onHandler).not.toHaveBeenCalled();
});

test.each([4500, 15500])("invalid %i ms stays visible until corrected", initial => {
  const change = vi.fn();
  function Controlled() {
    const [value, set] = useState<number | undefined>(initial);
    return <RingDurationField participantKey="desk" value={value} onChange={ms => { change(ms); set(ms); }} />;
  }
  render(<Controlled />);
  const field = screen.getByRole("spinbutton", { name: "Ring for" });
  expect(field).toHaveValue(initial / 1000);
  expect(field).toHaveAttribute("aria-invalid", "true");
  fireEvent.change(field, { target: { value: "16" } });
  expect(change).toHaveBeenCalledWith(16000);
  expect(field).toHaveAttribute("aria-invalid", "false");
  expect(screen.queryByText(/whole number/)).toBeNull();
});
