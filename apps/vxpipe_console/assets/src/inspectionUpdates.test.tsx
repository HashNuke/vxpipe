import { act, cleanup, fireEvent, render, screen } from "@testing-library/react";
import { afterEach, expect, test, vi } from "vitest";
import { createCallDetailsStore } from "@vxpipe/core";
import { InspectionConsole } from "./InspectionConsole";
import { callDetailsFixture } from "./admin/callDetailsFixtures";

const observe = vi.hoisted(() => vi.fn());
vi.mock("./observeCall", () => ({ observeCall: observe }));
afterEach(() => { cleanup(); vi.clearAllMocks(); vi.useRealTimers(); });

function deferred() {
  let resolve!: () => void;
  const promise = new Promise<void>(done => { resolve = done; });
  return { promise, resolve };
}

function setup() {
  const close = vi.fn();
  observe.mockReturnValue(close);
  const state = callDetailsFixture("ongoing");
  if (state.status !== "ready") throw new Error("Missing ongoing fixture");
  const baseline = state.controller.details.getSnapshot();
  const details = createCallDetailsStore(baseline);
  const refresh = vi.fn(async () => {});
  const view = render(<InspectionConsole initialHistoryFilters={{tools: "With details"}} tenantKey="tenant" controller={{ details, history: { refresh } }} />);
  expect(observe).toHaveBeenCalledWith("tenant", baseline.call.id, expect.any(Function));
  const emit = (event: string) => act(async () => { observe.mock.calls[0][2](event); });
  return { close, view, details, refresh, emit, baseline };
}

test("join reconciles, a burst during the read queues one more snapshot, and completion leaves", async () => {
  vi.useFakeTimers();
  const { close, refresh, emit, details, baseline } = setup();
  const held = deferred();
  refresh.mockReturnValueOnce(held.promise);
  await emit("joined");
  await emit("changed");
  await emit("changed");
  expect(refresh).toHaveBeenCalledTimes(1);
  await act(async () => held.resolve());
  expect(refresh).toHaveBeenCalledTimes(2);
  await act(async () => vi.advanceTimersByTimeAsync(10000));
  expect(refresh).toHaveBeenCalledTimes(2);
  refresh.mockImplementationOnce(async () => { details.replaceBaseline({ ...baseline, call: { ...baseline.call, state: "ended" } }); });
  await emit("changed");
  expect(close).toHaveBeenCalledOnce();
  await emit("changed");
  expect(refresh).toHaveBeenCalledTimes(3);
});

test("disconnection hides speech and polling remains active until a fresh join snapshot", async () => {
  vi.useFakeTimers();
  const { close, view, refresh, emit } = setup();
  await emit("joined");
  expect(screen.getByLabelText("Assistant is speaking")).toBeVisible();
  await emit("offline");
  expect(screen.getByText(/Reconnecting/)).toBeVisible();
  expect(screen.queryByLabelText("Assistant is speaking")).toBeNull();
  await act(async () => vi.advanceTimersByTimeAsync(10000));
  expect(refresh).toHaveBeenCalledTimes(2);
  const held = deferred();
  refresh.mockReturnValueOnce(held.promise);
  await emit("joined");
  expect(screen.queryByLabelText("Assistant is speaking")).toBeNull();
  await act(async () => held.resolve());
  expect(screen.getByLabelText("Assistant is speaking")).toBeVisible();
  view.unmount();
  expect(close).toHaveBeenCalledOnce();
});

test("revocation hides a previously readable call even with a refresh in flight", async () => {
  const { emit, refresh, close } = setup();
  const held = deferred();
  refresh.mockReturnValueOnce(held.promise);
  await emit("joined");
  await emit("revoked");
  await act(async () => held.resolve());
  expect(screen.getByRole("alert")).toBeVisible();
  expect(close).toHaveBeenCalledOnce();
});

test("failed rejoin attempts do not postpone fallback polling", async () => {
  vi.useFakeTimers();
  const { emit, refresh } = setup();
  await emit("offline");
  for (let attempt = 0; attempt < 4; attempt++) {
    await act(async () => vi.advanceTimersByTimeAsync(2500));
    await emit("offline");
  }
  expect(refresh).toHaveBeenCalledOnce();
});

test.each(["completed", "failed"] as const)("keeps an expanded pending tool in place through %s and duplicate snapshots", async status => {
  const { baseline, refresh, emit, details } = setup();
  const apply = (outcome: "pending" | "completed" | "failed") => {
    details.replaceBaseline({ ...baseline, timeline: baseline.timeline.map(item => item.kind !== "tool-call" ? item :
      { ...item, value: { ...item.value, status: outcome, response: outcome === "pending" ? undefined : "outcome" } }) });
  };
  act(() => apply("pending"));
  expect(screen.getByLabelText("Pending")).toBeVisible();
  fireEvent.click(screen.getByRole("button", { name: /Show details for update_variables/ }));
  refresh.mockImplementation(async () => apply(status));
  await emit("joined");
  await emit("changed");
  expect(screen.getByLabelText(status === "completed" ? "Completed" : "Error")).toBeVisible();
  expect(screen.getByRole("button", { name: /Hide details for update_variables/ })).toBeVisible();
  expect(screen.getAllByText("update_variables")).toHaveLength(1);
});

test("a network failure retries without showing stale speech", async () => {
  vi.useFakeTimers();
  const { refresh, emit } = setup();
  refresh.mockRejectedValueOnce(new TypeError("fetch failed"));
  await emit("joined");
  expect(screen.getByText(/Reconnecting/)).toBeVisible();
  await act(async () => vi.advanceTimersByTimeAsync(10000));
  expect(refresh).toHaveBeenCalledTimes(2);
  expect(screen.getByLabelText("Assistant is speaking")).toBeVisible();
});

test("reconciles delayed archive closure after an active call ends", async () => {
  vi.useFakeTimers();
  const { refresh, emit, details, baseline } = setup();
  const ended = { ...baseline, call: { ...baseline.call, state: "ended" as const } };
  refresh.mockImplementationOnce(async () => { details.replaceBaseline(ended); });
  await emit("joined");
  refresh.mockImplementationOnce(async () => { details.replaceBaseline({...ended,
    completeness: {...ended.completeness, state: "complete"}}); });
  await act(async () => vi.advanceTimersByTimeAsync(15000));
  expect(refresh).toHaveBeenCalledTimes(2);
});

test("traffic queued after a fresh join does not prolong reconnecting", async () => {
  const { refresh, emit } = setup();
  await emit("offline");
  const held = deferred();
  refresh.mockReturnValueOnce(held.promise).mockReturnValueOnce(deferred().promise);
  await emit("joined");
  await emit("changed");
  await act(async () => held.resolve());
  expect(screen.queryByText(/Reconnecting/)).toBeNull();
});
