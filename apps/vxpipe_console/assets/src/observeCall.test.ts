import { expect, test, vi } from "vitest";
import { Socket } from "phoenix";
import { observeCall } from "./observeCall";

test("navigation leaves the old channel and reuses Phoenix's page lifecycle handlers", () => {
  const meta = document.createElement("meta");
  meta.name = "csrf-token";
  meta.content = "fixture";
  document.head.append(meta);
  const connect = vi.spyOn(Socket.prototype, "connect").mockImplementation(() => {});
  const channels = vi.spyOn(Socket.prototype, "channel");
  try {
    const emit = vi.fn();
    const stop = observeCall("tenant", "one", emit)!;
    const first = channels.mock.results[0].value;
    const leave = vi.spyOn(first, "leave");
    stop();
    const finish = observeCall("tenant", "two", emit)!;
    first.trigger("changed", {});
    finish();
    expect(emit).not.toHaveBeenCalled();
    expect(leave).toHaveBeenCalledOnce();
    expect(connect.mock.instances[0]).toBe(connect.mock.instances[1]);
  } finally {
    meta.remove();
    vi.restoreAllMocks();
  }
});

test("a clean remote close reconnects while subscribed", async () => {
  vi.useFakeTimers();
  const meta = document.createElement("meta");
  meta.name = "csrf-token";
  meta.content = "fixture";
  document.head.append(meta);
  const connect = vi.spyOn(Socket.prototype, "connect").mockImplementation(() => {});
  const reset = vi.spyOn(Socket.prototype, "disconnect");
  const closed = vi.spyOn(Socket.prototype, "onClose");
  const stop = observeCall("tenant", "one", vi.fn())!;
  try {
    await closed.mock.calls[0][0](new CloseEvent("close", {code: 1000}));
    await vi.advanceTimersByTimeAsync(3000);
    expect(reset).toHaveBeenCalledOnce();
    expect(connect).toHaveBeenCalledTimes(2);
  } finally {
    stop();
    meta.remove();
    vi.restoreAllMocks();
    vi.useRealTimers();
  }
});
