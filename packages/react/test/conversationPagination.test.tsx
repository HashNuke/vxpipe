import { act, fireEvent, render, screen } from "@testing-library/react";
import { expect, test } from "vitest";
import { createCallDetailsStore, type CallDetailsTimelineEntity } from "@vxpipe/core";
import { CallConsole } from "../src/index.js";
import { createFixtureController } from "../stories/fixtureClient.js";

function message(index: number): CallDetailsTimelineEntity {
  return {
    id: `live-${index}`, revision: 1, sourceSequence: index, kind: "message",
    value: { id: `live-${index}`, occurredAt: new Date(Date.UTC(2026, 8, 16, 22, 30, index)).toISOString(),
      participantId: "support", text: `Live message ${index}`, state: "final" },
  };
}

test("a watcher on the latest live page continues seeing new speech across a page boundary", () => {
  const fixture = createFixtureController("conversation");
  const initial = fixture.details.getSnapshot();
  const details = createCallDetailsStore({ ...initial, timeline: Array.from({ length: 100 }, (_, index) => message(index + 1)) });
  render(<CallConsole controller={{ details, live: fixture.live }} />);
  expect(screen.getByText("Live message 100")).toBeVisible();
  act(() => { details.apply({ type: "timeline-upsert", callId: initial.call.id, entity: message(101) }); });
  expect(details.getSnapshot().timeline).toHaveLength(101);
  expect(screen.getByText("Live message 101")).toBeVisible();
});

test("starting from ready also follows speech across the first page boundary", async () => {
  const fixture = createFixtureController("ready");
  const details = createCallDetailsStore(fixture.details.getSnapshot());
  render(<CallConsole controller={{ details, live: fixture.live }} />);
  await act(async () => {
    await fixture.live!.connect();
    details.replaceBaseline({ ...fixture.details.getSnapshot(), timeline: Array.from({ length: 100 }, (_, index) => message(index + 1)) });
  });
  expect(screen.getByText("Live message 100")).toBeVisible();
  act(() => { details.apply({ type: "timeline-upsert", callId: details.getSnapshot().call.id, entity: message(101) }); });
  expect(details.getSnapshot().timeline).toHaveLength(101);
  expect(screen.getByText("Live message 101")).toBeVisible();
});

test("live updates preserve explicit browsing of an earlier page", () => {
  const fixture = createFixtureController("conversation");
  const initial = fixture.details.getSnapshot();
  const details = createCallDetailsStore({ ...initial, timeline: Array.from({ length: 101 }, (_, index) => message(index + 1)) });
  render(<CallConsole controller={{ details, live: fixture.live }} />);
  fireEvent.click(screen.getByRole("button", { name: "Previous conversation page" }));
  expect(screen.getByText("Live message 1")).toBeVisible();
  act(() => { details.apply({ type: "timeline-upsert", callId: initial.call.id, entity: message(102) }); });
  expect(screen.getByText("Live message 1")).toBeVisible();
  expect(screen.queryByText("Live message 102")).not.toBeInTheDocument();
  fireEvent.click(screen.getByRole("button", { name: "Next conversation page" }));
  expect(screen.getByText("Live message 102")).toBeVisible();
});

test("diagnostic transcript links open the matching participant turn on its bounded page", async () => {
  const { createLatencyFixture } = await import("../stories/latencyFixtures.js");
  const fixture = createFixtureController("conversation");
  const timeline = Array.from({ length: 205 }, (_, index) => message(index + 1));
  const target = timeline[150]!;
  if (target.kind !== "message") throw new Error("Expected message");
  target.value = { ...target.value, participantId: "caller", turnId: "turn-one" };
  const wrong = timeline[0]!;
  if (wrong.kind !== "message") throw new Error("Expected message");
  wrong.value = { ...wrong.value, turnId: "turn-one" };
  const details = createCallDetailsStore({ ...fixture.details.getSnapshot(), timeline });
  render(<CallConsole controller={{ details, latency: createLatencyFixture() }} />);
  fireEvent.click(screen.getByRole("button", { name: "Hide Messages" }));
  fireEvent.click(screen.getByRole("button", { name: "Metrics" }));
  fireEvent.click(await screen.findByRole("button", { name: "Expand metrics for VAD, Caller" }));
  fireEvent.click(screen.getByRole("button", { name: /End-of-turn detection for VAD, Caller, turn 1:/ }));
  fireEvent.click(screen.getByRole("button", { name: "View transcript" }));
  expect(screen.getByText("Live message 151")).toBeVisible();
  expect(screen.getByText("Page 2 of 3")).toBeVisible();
  expect(screen.getAllByRole("article")).toHaveLength(100);
  expect(document.activeElement).toHaveTextContent("Live message 151");
  fireEvent.click(screen.getByRole("button", { name: "Next conversation page" }));
  expect(screen.getByText("Live message 205")).toBeVisible();
});

test("an active history observer can pause and resume following at the bottom", () => {
  const initial = createFixtureController("conversation").details.getSnapshot();
  const details = createCallDetailsStore({ ...initial, timeline: [message(1)] });
  const {container} = render(<CallConsole inspectConversation controller={{details, history: {refresh: async () => {}}}} />);
  const transcript = container.querySelector(".vx-transcript")!;
  Object.defineProperties(transcript, {scrollHeight: {get: () => transcript.textContent?.includes("Live message 2") ? 600 : 200}, clientHeight: {value: 200}});
  function append(index: number) {
    act(() => { details.apply({ type: "timeline-upsert", callId: initial.call.id, entity: message(index) }); });
  }
  append(2);
  expect(transcript.scrollTop).toBe(400);
  transcript.scrollTop = 90;
  fireEvent.scroll(transcript);
  append(3);
  expect(transcript.scrollTop).toBe(90);
  transcript.scrollTop = 400;
  fireEvent.scroll(transcript);
  transcript.scrollTop = 399;
  append(4);
  expect(transcript.scrollTop).toBe(400);
});

test("uses pre-update geometry after tool expansion and follows a final message", () => {
  const initial = createFixtureController("conversation").details.getSnapshot();
  const details = createCallDetailsStore({ ...initial, timeline: [message(1)] });
  const {container} = render(<CallConsole inspectConversation controller={{details, history: {refresh: async () => {}}}} />);
  const transcript = container.querySelector(".vx-transcript")!;
  Object.defineProperties(transcript, {scrollHeight: {value: 600, configurable: true}, clientHeight: {value: 200}});
  transcript.scrollTop = 200;
  act(() => { details.apply({ type: "timeline-upsert", callId: initial.call.id, entity: message(2) }); });
  expect(transcript.scrollTop).toBe(200);
  transcript.scrollTop = 400;
  fireEvent.scroll(transcript);
  Object.defineProperty(transcript, "scrollHeight", { get: () => transcript.textContent?.includes("Live message 3") ? 800 : 600 });
  act(() => { details.replaceBaseline({...initial, call: {...initial.call, state: "ended"}, timeline: [message(1), message(2), message(3)]}); });
  expect(transcript.scrollTop).toBe(600);
});

test("an expansion before a new page preserves the current rows without a scroll event", () => {
  const initial = createFixtureController("conversation").details.getSnapshot();
  const details = createCallDetailsStore({ ...initial, timeline: Array.from({length: 100}, (_, i) => message(i + 1)) });
  const {container} = render(<CallConsole inspectConversation controller={{details, history: {refresh: async () => {}}}} />);
  const transcript = container.querySelector(".vx-transcript")!;
  Object.defineProperties(transcript, {scrollHeight: {value: 600}, clientHeight: {value: 200}});
  act(() => { details.apply({ type: "timeline-upsert", callId: initial.call.id, entity: message(101) }); });
  expect(screen.getByText("Live message 100")).toBeVisible();
});
