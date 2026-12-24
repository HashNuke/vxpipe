import { act, cleanup, fireEvent, render, screen } from "@testing-library/react";
import type { ReactNode } from "react";
import { afterEach, expect, test, vi } from "vitest";
import { createCallDetailsStore, type CallConsoleController } from "@vxpipe/core";
import { callDetailsFixture } from "./callDetailsFixtures";

const callConsole = vi.fn();
vi.mock("@vxpipe/react", () => ({
  CallConsole: (props: {
    header?: ReactNode;
    headerContext?: ReactNode;
    layout?: "contained" | "fill";
    maxHeight?: string;
  }) => {
    callConsole(props);
    return (
      <div data-layout={props.layout} data-testid="call-console">
        <div data-testid="console-header">{props.header}</div>
        <div data-testid="console-header-context">{props.headerContext}</div>
        Reusable call console
      </div>
    );
  },
}));

import { CallDetailsPage } from "./CallDetailsPage";
import { CallDetailsConsoleHeader } from "./CallDetailsConsoleHeader";

function recordingController(recording: unknown) {
  const snapshot = { call: { id: "call-1", recording }, completeness: { state: "complete" } };
  return {
    details: {
      getSnapshot: vi.fn(() => snapshot),
      subscribe: vi.fn(() => () => undefined),
    },
  } as unknown as CallConsoleController;
}

afterEach(() => {
  cleanup();
  callConsole.mockClear();
});

const context = {
  tenant: { key: "tn_demo_01", name: "Demo workspace" },
  flow: {
    id: "delivery-rescheduling",
    name: "Delivery rescheduling",
    latestRevision: 4,
    publishedRevision: 3,
  },
  callId: "call-1",
  flowRevision: 3,
};

const readySnapshot = { call: { id: "call-1" }, completeness: { state: "complete" } };

const controller = {
  details: {
    getSnapshot: vi.fn(() => readySnapshot),
    subscribe: vi.fn(() => () => undefined),
  },
} as unknown as CallConsoleController;

test("uses the existing header labels as return links without adding workspace tabs", () => {
  render(
    <CallDetailsPage
      state={{ status: "ready", ...context, controller, completeness: "complete" }}
      theme="light"
    />,
  );

  expect(screen.getByRole("heading", { name: "Call details" })).toHaveClass(
    "sr-only",
  );
  expect(screen.getByTestId("console-header")).toHaveTextContent("Vxpipe");
  expect(screen.getByTestId("console-header")).toHaveTextContent("Demo workspace");
  expect(screen.getByTestId("console-header")).toHaveTextContent("Delivery rescheduling");
  expect(screen.getByRole("navigation", { name: "Breadcrumb" })).toBeVisible();
  expect(screen.getByRole("link", { name: "Tenants" })).toHaveAttribute("href", "/admin");
  expect(screen.getByRole("link", { name: "Demo workspace" })).toHaveAttribute("href", "/admin/tenants/tn_demo_01/flows");
  expect(screen.getByRole("link", { name: "Delivery rescheduling" })).toHaveAttribute("href", "/admin/tenants/tn_demo_01/calls?flow_id=delivery-rescheduling");
  expect(screen.queryByRole("navigation", { name: "Tenant workspace" })).not.toBeInTheDocument();
  expect(screen.getByText("call-1")).toBeVisible();
  expect(screen.getByTestId("console-header")).toHaveTextContent("v3");
  expect(screen.getByTestId("console-header")).toHaveTextContent("call-1");
  expect(screen.getByTestId("console-header-context")).not.toHaveTextContent("call-1");
  expect(
    screen.queryByRole("navigation", { name: "Primary navigation" }),
  ).not.toBeInTheDocument();
  expect(screen.getByTestId("call-console")).toBeVisible();
  expect(screen.getByTestId("call-console")).toHaveAttribute("data-layout", "fill");
  expect(callConsole).toHaveBeenCalledWith(
    expect.objectContaining({
      controller,
      headerContext: expect.anything(),
      inspectConversation: true,
      theme: "light",
      header: expect.anything(),
      layout: "fill",
    }),
  );
  const props = callConsole.mock.calls[0]?.[0];
  expect(props.maxHeight).toBeUndefined();
});

test("keeps loading, unavailable, and malformed states distinct", () => {
  const view = render(
    <CallDetailsPage state={{ status: "loading", ...context }} />,
  );
  expect(screen.getByRole("main")).toHaveAttribute("aria-busy", "true");
  expect(screen.queryByTestId("call-console")).not.toBeInTheDocument();
  expect(screen.getByText("Vxpipe")).toBeVisible();
  expect(screen.getByText("Demo workspace")).toBeVisible();
  expect(screen.getByText("Delivery rescheduling")).toBeVisible();
  expect(screen.getByRole("link", { name: "Tenants" })).toHaveAttribute("href", "/admin");

  view.rerender(
    <CallDetailsPage
      state={{ status: "unavailable", ...context, message: "Storage is unavailable." }}
    />,
  );
  expect(screen.getByRole("alert")).toHaveTextContent("Call unavailable");
  expect(screen.getByText("call-1")).toBeVisible();
  expect(screen.getByRole("link", { name: "Demo workspace" })).toBeVisible();

  view.rerender(
    <CallDetailsPage
      state={{ status: "malformed", ...context, message: "Invalid participants." }}
    />,
  );
  expect(screen.getByRole("alert")).toHaveTextContent("Call data could not be read");
  expect(screen.getByRole("alert")).toHaveTextContent("Invalid participants.");
});

test("clears the partial history warning when the archive gap is filled", () => {
  const state = callDetailsFixture("partial-archive");
  if (state.status !== "ready") throw new Error("Expected a ready call");
  const snapshot = state.controller.details.getSnapshot();
  const store = createCallDetailsStore(snapshot);
  render(<CallDetailsPage state={{...state, controller: {details: store}}} />);
  const warning = screen.getByRole("button", { name: "Partial history" });
  expect(warning).toHaveAccessibleDescription("Some messages or events may be missing from this call’s history.");
  fireEvent.click(warning);
  expect(screen.getByRole("dialog")).toBeVisible();
  act(() => { store.replaceBaseline({...snapshot, completeness: {
    state: "complete", missingSequenceCount: 0, droppedLiveRecords: 0,
  }}); });
  expect(screen.queryByRole("button", { name: "Partial history" })).toBeNull();
  expect(screen.getByText("Call warnings cleared")).toHaveAttribute("aria-live", "polite");
  act(() => { store.replaceBaseline(snapshot); });
  expect(screen.getByRole("button", { name: "Partial history" })).toHaveAttribute("aria-expanded", "false");
});

test("offers a recording download when the call was recorded", () => {
  render(
    <CallDetailsPage
      state={{
        status: "ready",
        ...context,
        controller: recordingController({ status: "recorded" }),
        completeness: "complete",
      }}
    />,
  );

  expect(screen.getByLabelText("Call recording")).toHaveAttribute(
    "src", "/api/tenants/tn_demo_01/calls/call-1/recording.wav",
  );
  const link = screen.getByRole("link", { name: "Download recording" });
  expect(link).toHaveAttribute(
    "href",
    "/api/tenants/tn_demo_01/calls/call-1/recording.mka",
  );
  expect(screen.queryByText("Not recorded")).not.toBeInTheDocument();
  expect(screen.queryByText(/unavailable/i)).not.toBeInTheDocument();
});

test("notes a call without a recording instead of linking a file", () => {
  render(
    <CallDetailsPage
      state={{
        status: "ready",
        ...context,
        controller: recordingController({ status: "not_requested" }),
        completeness: "complete",
      }}
    />,
  );

  expect(screen.getByText("Not recorded")).toBeVisible();
  expect(screen.queryByRole("link", { name: "Download recording" })).not.toBeInTheDocument();
});

test("notes an unavailable recording without linking a file", () => {
  render(
    <CallDetailsPage
      state={{
        status: "ready",
        ...context,
        controller: recordingController({ status: "unavailable", reason: "storage_unconfigured" }),
        completeness: "complete",
      }}
    />,
  );

  expect(screen.getByText("Recording unavailable")).toBeVisible();
  expect(screen.queryByRole("link", { name: "Download recording" })).not.toBeInTheDocument();
});

test("the live archive status replaces the download when recording access changes", () => {
  const state = callDetailsFixture("recorded");
  if (state.status !== "ready") throw new Error("Expected a ready call");
  const snapshot = state.controller.details.getSnapshot();
  const details = createCallDetailsStore(snapshot);
  const view = render(<CallDetailsPage state={{ ...state, controller: { details } }} />);
  expect(screen.getByRole("link", { name: "Download recording" })).toBeVisible();
  act(() => details.replaceBaseline({
    ...snapshot,
    call: { ...snapshot.call, revision: snapshot.call.revision + 1,
      recording: { status: "unavailable", reason: "storage_unconfigured" } },
  }));
  expect(screen.queryByRole("link", { name: "Download recording" })).toBeNull();
  expect(screen.getByText("Recording unavailable")).toBeVisible();
  view.rerender(<CallDetailsPage state={state} />);
  expect(screen.getByRole("link", { name: "Download recording" })).toBeVisible();
});

test("the header shows only the ID suffix and copies the full ID without a revision", async () => {
  const writeText = vi.fn().mockResolvedValue(undefined);
  const callId = "018f27a2-51d5-77c9-a44f-e5c648bf8495";
  vi.stubGlobal("navigator", { ...navigator, clipboard: { writeText } });
  try {
    render(<CallDetailsPage state={{ ...context, status: "loading", flowRevision: null, callId }} />);
    expect(screen.getByText("…bf8495")).toBeVisible();
    expect(screen.queryByText(callId)).toBeNull();
    await act(async () => fireEvent.click(screen.getByRole("button", { name: "Copy call ID" })));
    expect(writeText).toHaveBeenCalledWith(callId);
    expect(screen.getByText("Copied")).toBeVisible();
  } finally {
    vi.unstubAllGlobals();
  }
});

test("a history gap takes priority over exclusions and clears without replacing playback", () => {
  const state = callDetailsFixture("recorded-exclusions");
  if (state.status !== "ready") throw new Error("Expected a recorded call");
  const baseline = state.controller.details.getSnapshot();
  const details = createCallDetailsStore(baseline);
  render(<CallDetailsPage state={{ ...state, controller: { details } }} />);
  const player = screen.getByLabelText("Call recording") as HTMLAudioElement;
  player.currentTime = 3;
  act(() => { details.replaceBaseline({ ...baseline, completeness: {
    state: "incomplete", missingSequenceCount: 1, droppedLiveRecords: 0,
  } }); });
  fireEvent.click(screen.getByRole("button", { name: "Partial history, Recorded with exclusions" }));
  expect(screen.getByRole("dialog")).toHaveTextContent(/Partial history.*Recorded with exclusions/);
  act(() => { details.replaceBaseline(baseline); });
  expect(screen.getByRole("button", { name: "Recorded with exclusions" })).toBeVisible();
  expect(screen.getByLabelText("Call recording")).toBe(player);
  expect(player.currentTime).toBe(3);
});

test("the header keeps the indicator after the call ID without a flow or version", () => {
  render(<CallDetailsConsoleHeader breadcrumbs={[{ label: "Tenants", href: "/admin" }]}
    flowRevision={null} callId="call-1" indicator={<button>Partial history</button>} />);
  const [copy, indicator] = screen.getAllByRole("button");
  expect(indicator).toHaveAccessibleName("Partial history");
  expect(copy).toHaveAccessibleName("Copy call ID");
});
