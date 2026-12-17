import { fireEvent, render, screen } from "@testing-library/react";
import { expect, test, vi } from "vitest";
import {
  createCallDetailsController,
  createCallDetailsStore,
  type CallConsoleController,
  type CallDetailsSnapshot,
} from "@vxpipe/core";
import { CallConsole } from "../src/index.js";

function mockEndpointResponse(
  state: CallDetailsSnapshot["call"]["state"] = "ended",
): CallDetailsSnapshot {
  return {
    schemaVersion: 1,
    call: {
      id: "remote-call-001",
      revision: 1,
      state,
      createdAt: "2026-09-16T08:00:00.000Z",
      startedAt: "2026-09-16T08:00:01.000Z",
      endedAt: state === "ended" ? "2026-09-16T08:02:15.000Z" : null,
      terminalReason: null,
      durationMs: 134_000,
    },
    incarnation: { roomId: "room-001", incarnationId: "inc-001" },
    participants: [
      {
        id: "assistant",
        revision: 1,
        value: {
          id: "assistant",
          name: "Assistant",
          role: "agent",
          state: state === "ended" ? "left" : "listening",
          description: null,
          capabilities: [],
          systemPrompt: null,
          transferPolicies: [],
          tools: [],
        },
      },
    ],
    timeline: [
      {
        id: "remote-message-1",
        revision: 1,
        sourceSequence: 1,
        kind: "message",
        value: {
          id: "remote-message-1",
          participantId: "assistant",
          text: "Loaded from call history",
          occurredAt: "2026-09-16T08:00:02.000Z",
          state: "final",
        },
      },
    ],
    variables: { state: "unavailable", reason: "not-captured" },
    metrics: [],
    metricsAvailability: { state: "unavailable", reason: "not-loaded" },
    completeness: {
      state: "complete",
      missingSequenceCount: 0,
      droppedLiveRecords: 0,
    },
  };
}

test("a transfer jumps to its scoped tool card when invocation IDs repeat", () => {
  const response = mockEndpointResponse();
  const occurredAt = response.call.createdAt;
  const tools = ["first", "second"].map(id => ({ id, kind: "tool-call" as const, revision: 1,
    value: { id, toolCallId: "shared", occurredAt, name: id, status: "completed" as const } }));
  const trigger = { type: "model" as const, toolCallId: "shared", conversationItemId: "second" };
  response.timeline = [...tools, { kind: "activity", id: "transfer", revision: 1,
    value: { id: "transfer", occurredAt, kind: "transfer", text: "Transfer to Billing", trigger } }];
  render(<CallConsole inspectConversation initialHistoryFilters={{ events: "Call events" }} controller={{ details: createCallDetailsStore(response) }} />);
  fireEvent.click(screen.getByRole("button", { name: "Agent tool call" }));
  expect(document.activeElement).toHaveTextContent("second");
});

test("labels entry transfer triggers by reason", () => {
  for (const [reason, label] of [
    ["opening_completed", "Entry: opening finished"],
    ["key_wait_elapsed", "Entry: no key pressed"],
  ] as const) {
    const response = mockEndpointResponse();
    const occurredAt = response.call.createdAt;
    response.timeline = [{ kind: "activity" as const, id: `transfer-${reason}`, revision: 1,
      value: { id: `transfer-${reason}`, occurredAt, kind: "transfer" as const,
        text: "Transfer to Reception", trigger: { type: "entry" as const, reason } } }];
    const { unmount } = render(<CallConsole inspectConversation initialHistoryFilters={{ events: "Call events" }} controller={{ details: createCallDetailsStore(response) }} />);
    expect(screen.getByText(label)).toBeVisible();
    unmount();
  }
});

test("labels an ended call with no key pressed", () => {
  const response = mockEndpointResponse();
  response.call.terminalReason = "no_key_pressed";
  render(<CallConsole controller={{ details: createCallDetailsStore(response) }} />);
  expect(screen.getByText("Call ended: no key pressed")).toBeVisible();
});

test("labels a listening cue without changing participant media state", () => {
  const response = mockEndpointResponse();
  const entity = response.timeline[0]!;
  if (entity.kind !== "message") throw new Error("fixture message missing");
  Object.assign(entity.value, { text: "嗯，okay", agentMode: "listener", outputPurpose: "backchannel", spokenRange: { start: 0, end: 2 } });
  const details = createCallDetailsStore(response);
  render(<CallConsole controller={{ details }} />);
  expect(screen.getByRole("article")).toHaveTextContent("嗯，okay");
  expect(screen.getByText("Backchannel")).toBeVisible();
  expect(document.querySelector("mark")?.textContent).toBe("嗯，");
  expect(details.getSnapshot().participants[0]?.value.state).toBe("left");
});

test("keeps JSON-looking human speech literal and does not label input mode as a cue", () => {
  const response = mockEndpointResponse();
  const entity = response.timeline[0]!;
  if (entity.kind !== "message") throw new Error("fixture message missing");
  Object.assign(entity.value, { text: '{"message":"literal"}', agentMode: "listener" });
  render(<CallConsole controller={{ details: createCallDetailsStore(response) }} />);
  expect(screen.getByText('{"message":"literal"}')).toBeVisible();
  expect(screen.queryByText("Backchannel")).not.toBeInTheDocument();
});

test("does not render empty dialogue as a speech bubble", () => {
  const response = mockEndpointResponse();
  const entity = response.timeline[0]!;
  if (entity.kind !== "message") throw new Error("fixture message missing");
  entity.value.text = " \n";
  render(<CallConsole controller={{ details: createCallDetailsStore(response) }} />);
  expect(screen.queryAllByRole("article")).toHaveLength(0);
  expect(screen.getByText("No call active")).toBeVisible();
});

test("renders an ended call from a mocked endpoint response without live controls", () => {
  const details = createCallDetailsStore(mockEndpointResponse());
  const controller: CallConsoleController = { details };

  render(<CallConsole controller={controller} />);

  expect(screen.getByText("Loaded from call history")).toBeVisible();
  expect(screen.getByText("Call ended")).toBeVisible();
  expect(screen.queryByRole("button", { name: "Call" })).not.toBeInTheDocument();
  expect(screen.queryByRole("group", { name: "Input audio" })).not.toBeInTheDocument();
  expect(screen.queryByRole("textbox", { name: "Message" })).not.toBeInTheDocument();
});

test("renders an ongoing remote call without joining its RTVI session", () => {
  const response = mockEndpointResponse("running");
  response.call.durationMs = null;
  const store = createCallDetailsStore(response);
  const history = createCallDetailsController({
    store,
    loader: {
      refresh: vi.fn(async () => mockEndpointResponse("running")),
    },
  });
  const controller: CallConsoleController = { details: history, history };

  render(<CallConsole controller={controller} />);

  expect(screen.getByText("Loaded from call history")).toBeVisible();
  expect(screen.getByText("In progress")).toBeVisible();
  expect(screen.getByText("—")).toBeVisible();
  expect(screen.queryByText("00:00")).not.toBeInTheDocument();
  expect(screen.queryByRole("button", { name: "Leave call" })).not.toBeInTheDocument();
});

test("distinguishes unavailable metrics from an available empty report", () => {
  const unavailable = createCallDetailsStore(mockEndpointResponse());
  const { unmount } = render(
    <CallConsole controller={{ details: unavailable }} initialTab="metrics" />,
  );

  expect(screen.getByText("Metrics unavailable.")).toBeVisible();
  unmount();

  const emptyResponse = mockEndpointResponse();
  emptyResponse.metricsAvailability = { state: "available" };
  const empty = createCallDetailsStore(emptyResponse);
  render(<CallConsole controller={{ details: empty }} initialTab="metrics" />);

  expect(screen.getByText("No metrics recorded.")).toBeVisible();
});

test("preserves repeated metric observations for the same target and label", () => {
  const response = mockEndpointResponse();
  response.metricsAvailability = { state: "available" };
  response.metrics = [10, 20].map((value, index) => ({
    id: `attempt-${index + 1}`,
    revision: index + 1,
    value: {
      label: "Input tokens",
      value,
      unit: "tokens",
      source: `LLM provider · attempt ${index + 1}`,
      description: "Provider-reported input tokens",
      scope: {
        kind: "participant-capability" as const,
        participantId: "assistant",
        capability: "LLM",
      },
    },
  }));

  const details = createCallDetailsStore(response);
  render(<CallConsole controller={{ details }} initialTab="metrics" />);

  expect(screen.getByRole("group", { name: "Input tokens summary for LLM, Assistant" })).toHaveTextContent("Total30");
  fireEvent.click(screen.getByRole("button", { name: "Expand metrics for LLM, Assistant" }));
  expect(
    screen.getByRole("button", { name: "Input tokens for LLM, Assistant: 10 tokens" }),
  ).toBeVisible();
  expect(
    screen.getByRole("button", { name: "Input tokens for LLM, Assistant: 20 tokens" }),
  ).toBeVisible();
});

const technicalKinds = [
  "usage_observed", "agent_output_delivery_progressed", "agent_output_delivered",
  "agent_output_delivery_started", "participant_transcription_final",
  "participant_turn_started", "agent_turn_completed",
];

test("technical archive facts are opt-in without hiding conversation or losing stored evidence", () => {
  const response = mockEndpointResponse();
  const kinds = [...technicalKinds, "agent_turn_failed", "agent_turn_interrupted", "future_event"];
  response.timeline = [...response.timeline, ...kinds.map((eventKind, index) => ({
    id: eventKind, revision: 1, sourceSequence: index + 2, kind: "activity" as const,
    value: { id: eventKind, occurredAt: "2026-09-16T08:00:03.000Z", text: eventKind,
      kind: "call" as const, eventKind },
  }))];
  const details = createCallDetailsStore(response);
  render(<CallConsole controller={{ details }} />);
  for (const kind of kinds) expect(screen.queryByText(kind)).not.toBeInTheDocument();
  fireEvent.click(screen.getByRole("button", { name: "Show Events" }));
  for (const kind of technicalKinds) expect(screen.queryByText(kind)).not.toBeInTheDocument();
  for (const kind of kinds.slice(7)) expect(screen.getByText(kind)).toBeVisible();
  expect(screen.getByText("Loaded from call history")).toBeVisible();
  fireEvent.click(screen.getByRole("button", { name: "Show Technical events" }));
  for (const kind of technicalKinds) expect(screen.getByText(kind)).toBeVisible();
  const shown = screen.getAllByText(new RegExp(`^(${technicalKinds.join("|")})$`));
  expect(shown.map((node) => node.textContent)).toEqual(technicalKinds);
  fireEvent.click(screen.getByRole("button", { name: "Hide Technical events" }));
  expect(details.getSnapshot().timeline).toHaveLength(kinds.length + 1);
  for (const kind of technicalKinds) expect(screen.queryByText(kind)).not.toBeInTheDocument();
});

test("pages technical events after filtering so bookkeeping cannot conceal messages", () => {
  const response = mockEndpointResponse();
  response.timeline = [...Array.from({ length: 250 }, (_, index) => ({
    id: `progress-${index}`, revision: 1, sourceSequence: index + 1, kind: "activity" as const,
    value: { id: `progress-${index}`, occurredAt: "2026-09-16T08:00:01.000Z",
      text: `Progress ${index}`, kind: "call" as const, eventKind: "agent_output_delivery_progressed" },
  })), ...response.timeline];
  render(<CallConsole controller={{ details: createCallDetailsStore(response) }} />);
  expect(screen.getByText("Loaded from call history")).toBeVisible();
  fireEvent.click(screen.getByRole("button", { name: "Show Technical events" }));
  expect(screen.getAllByText(/^Progress /)).toHaveLength(100);
  fireEvent.click(screen.getByRole("button", { name: "Next conversation page" }));
  expect(screen.getAllByText(/^Progress /)).toHaveLength(100);
  fireEvent.click(screen.getByRole("button", { name: "Next conversation page" }));
  expect(screen.getByText("Loaded from call history")).toBeVisible();
  fireEvent.click(screen.getByRole("button", { name: "Hide Technical events" }));
  expect(screen.getByText("Loaded from call history")).toBeVisible();
});

function responseHistory(state: "running" | "ended"): CallDetailsSnapshot {
  const snapshot = mockEndpointResponse(state);
  const event = { source: "data_request" as const, eventId: "received", conversationItemId: "response" };
  const edit = { source: "api" as const, eventId: "edited", conversationItemId: "later" };
  snapshot.variables = { state: "available", value: { revision: 3, source: "api", eventId: edit.eventId,
    sections: {
      crm: { revision: 1, value: { found: false, other: "untouched" }, properties: [
        { path: ["found"], lastSetter: event }, { path: ["other"], lastSetter: event },
      ] },
      profile: { revision: 2, value: { name: "April", tier: "Silver" }, properties: [
        { path: ["name"], lastSetter: event }, { path: ["tier"], lastSetter: edit },
      ] },
    } } };
  snapshot.timeline = [
    { kind: "activity", id: "response", revision: 2, value: { id: "response", kind: "call",
      eventKind: "call_variables_updated", text: "Data request response", occurredAt: "2026-09-16T08:00:15.000Z",
      variableUpdate: { source: event.source, eventId: event.eventId, globalRevision: 2, success: false,
        requestId: "84c6848e-dab5-4807-92e2-d38fb3b41cdb", changes: {
          crm: [{ path: ["found"], value: false }], profile: [{ path: ["name"], value: "April" }, { path: ["tier"], value: "Gold" }],
        } } } },
    { kind: "activity", id: "later", revision: 3, value: { id: "later", kind: "call",
      eventKind: "call_variables_updated", text: "API update", occurredAt: "2026-09-16T08:00:20.000Z",
      variableUpdate: { source: edit.source, eventId: edit.eventId, globalRevision: 3, changes: {
        profile: [{ path: ["tier"], value: "Silver" }],
      } } } },
  ];
  return snapshot;
}

test.each(["running", "ended"] as const)("follows two sections to one response and only the later edit to an API update on %s calls", state => {
  const details = createCallDetailsStore(responseHistory(state));
  render(<CallConsole controller={{ details }} initialTab="variables" inspectConversation />);
  for (const index of [0, 1]) {
    const buttons = screen.getAllByRole("button", { name: /Data request response/ });
    expect(buttons).toHaveLength(2);
    expect(screen.getByRole("button", { name: "Source unavailable" })).toBeDisabled();
    fireEvent.click(buttons[index]!);
    const card = document.activeElement;
    expect(card).toHaveAccessibleName("Data request response");
    expect(card).toHaveTextContent("Unsuccessful");
    expect(card).toHaveTextContent("found");
    expect(card).toHaveTextContent("false");
    expect(card).toHaveTextContent("Gold");
    expect(card).not.toHaveTextContent("Silver");
    expect(card).not.toHaveTextContent("untouched");
    expect(card).not.toHaveTextContent("84c6848e");
    fireEvent.click(screen.getByRole("button", { name: "Variables" }));
  }
  fireEvent.click(screen.getByRole("button", { name: /API update/ }));
  expect(document.activeElement).toHaveAccessibleName("API update");
  expect(document.activeElement).toHaveTextContent("Silver");
  expect(document.activeElement).not.toHaveTextContent("Unsuccessful");
});

test("never guesses a variable source by item ID when the event is unavailable or mismatched", () => {
  const snapshot = responseHistory("ended");
  const [item] = snapshot.timeline;
  if (item?.kind !== "activity" || !item.value.variableUpdate) throw new Error("Missing test event");
  item.value.variableUpdate.eventId = "elsewhere";
  snapshot.timeline = [item];
  render(<CallConsole controller={{ details: createCallDetailsStore(snapshot) }} initialTab="variables" inspectConversation />);
  const missing = screen.getAllByRole("button", { name: "Source unavailable" });
  expect(missing).toHaveLength(4);
  for (const button of missing) expect(button).toBeDisabled();
});

test("withheld decisions are distinct from resets and an empty write shows no unrelated values", () => {
  const snapshot = responseHistory("ended");
  const [item] = snapshot.timeline;
  if (item?.kind !== "activity" || item.value.variableUpdate?.source !== "data_request") throw new Error("Missing test event");
  const update = { ...item.value.variableUpdate, success: undefined, changes: { crm: [] } };
  snapshot.timeline = [
    { ...item, value: { ...item.value, variableUpdate: update } },
    { ...item, id: "clear", value: { ...item.value, id: "clear", text: "Data request decision cleared",
      variableUpdate: { ...update, eventId: "cleared", decisionCleared: true, globalRevision: 3,
        changes: { crm: [{ path: ["found"], value: null }] } } } },
  ];
  render(<CallConsole controller={{ details: createCallDetailsStore(snapshot) }} inspectConversation
    initialHistoryFilters={{ events: "Call events" }} />);
  expect(screen.getByRole("article", { name: "Data request response" })).toHaveTextContent("No fields changed");
  expect(screen.getByRole("article", { name: "Data request decision cleared" })).toHaveTextContent("Cleared");
  expect(screen.queryByText("Unsuccessful")).not.toBeInTheDocument();
});

test("distinguishes dotted keys from nested fields on both sides of the link", () => {
  const snapshot = responseHistory("ended");
  const [item] = snapshot.timeline;
  if (item?.kind !== "activity" || !item.value.variableUpdate) throw new Error("Missing test event");
  const paths = [["tier.name"], ["tier", "name"]];
  const event = { source: "data_request" as const, eventId: "received", conversationItemId: "response" };
  item.value.variableUpdate.changes = { customer: paths.map(path => ({ path, value: "gold" })) };
  snapshot.variables = { state: "available", value: { revision: 2, sections: {
    customer: { revision: 1, value: { "tier.name": "gold", tier: { name: "gold" } },
      properties: paths.map(path => ({ path, lastSetter: event })) },
  } } };
  render(<CallConsole controller={{ details: createCallDetailsStore(snapshot) }} initialTab="variables" inspectConversation />);
  expect(screen.getByText("“tier.name”")).toBeVisible();
  expect(screen.getByText("tier.name")).toBeVisible();
  fireEvent.click(screen.getAllByRole("button", { name: /Data request response/ })[0]!);
  expect(document.activeElement).toHaveTextContent("customer.“tier.name”");
  expect(document.activeElement).toHaveTextContent("customer.tier.name");
});

const quality = {
  callId: "remote-call-001",
  legs: [{
    id: "leg-a", label: "Library · SIP",
    inbound: { packetLossPercent: 0, peakJitterMs: 24, underruns: 2, missingAudioMs: 60 },
    outbound: { packetLossPercent: 0.1, peakJitterMs: 9 },
  }],
};

test("Audio Quality respects the host default and Conversation filters", async () => {
  render(<CallConsole inspectConversation audioQuality={quality}
    initialHistoryFilters={{ audioQuality: "Hide" }}
    controller={{ details: createCallDetailsStore(mockEndpointResponse()) }} />);
  const tab = () => screen.queryByRole("button", { name: "Audio Quality" });
  expect(tab()).toBeNull();
  fireEvent.click(screen.getByRole("button", { name: "Filters" }));
  const toggle = screen.getByRole("combobox", { name: "Audio Quality" });
  expect(toggle).toHaveTextContent("Hide");
  fireEvent.keyDown(toggle, { key: "Enter" });
  fireEvent.click(await screen.findByRole("option", { name: "Show" }));
  fireEvent.click(screen.getByRole("button", { name: "Close dialog" }));
  fireEvent.click(tab()!);
  expect(screen.getByText("0%")).toBeVisible();
  expect(screen.getByText("24 ms")).toBeVisible();
  expect(screen.getAllByText("—")).toHaveLength(2);
  fireEvent.click(screen.getByRole("button", { name: "Conversation" }));
  fireEvent.click(screen.getByRole("button", { name: "Filters" }));
  fireEvent.click(screen.getByText("Reset to defaults"));
  fireEvent.click(screen.getByRole("button", { name: "Close dialog" }));
  expect(tab()).toBeNull();
});

test("Audio Quality falls back to Conversation for missing, empty or stale data", () => {
  const props = {inspectConversation: true, controller:{ details:createCallDetailsStore(mockEndpointResponse()) },
    initialTab: "audioQuality" as const};
  const {rerender} = render(<CallConsole {...props} audioQuality={quality} />);
  expect(screen.getByText("Packet loss")).toBeVisible();
  for (const data of [{...quality,callId:"different"}, {...quality,legs:[]}, undefined]) {
    rerender(<CallConsole {...props} audioQuality={data} />);
    expect(screen.queryByText("Packet loss")).toBeNull();
    expect(screen.queryByText("Audio Quality")).toBeNull();
    expect(screen.getByRole("button", {name:"Conversation"})).toHaveAttribute("aria-current","page");
  }
  fireEvent.click(screen.getByRole("button", {name:"Filters"}));
  expect(screen.queryByRole("combobox",{name:"Audio Quality"})).toBeNull();
});

test("inspection shows coverage and source alongside measured loss and partial remote reports", () => {
  const snapshot = mockEndpointResponse();
  snapshot.audioQuality = {callId: snapshot.call.id, legs: [{
    id: "stream", label:"Caller · SIP", codec:"PCMU",
    inbound: { observation:"Local", coverageMs:1200, missing:1, expected:60, packetLossPercent:1.67, jitterMs:2 },
    outbound: { observation:"Remote", stale:true, partial:true },
  }]};
  render(<CallConsole initialTab="audioQuality" controller={{ details:createCallDetailsStore(snapshot) }} />);
  expect(screen.getByText("1 of 60")).toBeVisible();
  expect(screen.getByText("1.67%")).toBeVisible();
  expect(screen.getByText("1.2 s")).toBeVisible();
  expect(screen.getByText(/Remote · Stale · Partial/)).toBeVisible();
});

test("failed measurement reads keep conversation available without suggesting zero loss", () => {
  render(<CallConsole controller={{details:createCallDetailsStore({...mockEndpointResponse(),audioQualityUnavailable:true})}}/>);
  expect(screen.getByText("Audio quality measurements could not be loaded.")).toBeVisible();
  expect(screen.queryByRole("button",{name:"Audio Quality"})).toBeNull();
});
