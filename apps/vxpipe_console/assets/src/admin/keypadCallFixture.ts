import type { ActivityEvent, CallDetailsSnapshot, CallDetailsTimelineEntity, Participant } from "@vxpipe/core";

export function keypadCallFixture(base: CallDetailsSnapshot): CallDetailsSnapshot {
  const started = Date.parse(base.call.startedAt ?? base.call.createdAt);
  const at = (seconds: number) => new Date(started + seconds * 1000).toISOString();
  const timeline: CallDetailsTimelineEntity[] = [];
  function activity(seconds: number, event: Omit<ActivityEvent, "occurredAt">) {
    timeline.push({ kind: "activity", id: event.id, revision: 1,
      value: { ...event, occurredAt: at(seconds) } });
  }
  function press(seconds: number, key: string, pressedBy: string, eventId: string,
    outcome: NonNullable<ActivityEvent["keypad"]>["outcome"], ownerName?: string) {
    activity(seconds, { kind: "call", eventKind: "keypad_pressed", id: eventId,
      text: `Keypad press ${key}`, keypad: { key, pressedBy, eventId, outcome, ownerName } });
  }
  function transfer(seconds: number, phase: "started" | "completed" | "failed", destination: string,
    trigger: NonNullable<ActivityEvent["trigger"]>) {
    activity(seconds, { kind: "transfer", eventKind: `participant_transfer_${phase}`,
      id: `transfer-${seconds}`, text: `Transfer to ${destination} · ${phase}`, trigger });
  }
  function say(seconds: number, participantId: string, text: string) {
    const id = `message-${seconds}`;
    timeline.push({ kind: "message", id, revision: 1,
      value: { id, occurredAt: at(seconds), participantId, text, state: "final" } });
  }
  press(1, "3", "caller", "dtmf-001", { status: "ignored", reason: "opening_playing" }, "Entry");
  say(5, "reception", "For a callback, press 1. How else can I help?");
  press(9, "1", "caller", "dtmf-002", { status: "applied", action: "Set service_request.callback_requested = true" });
  say(15, "caller", "Could you put me through to the front desk?");
  timeline.push({ kind: "tool-call", id: "save-department", revision: 1,
    value: { id: "save-department", toolCallId: "tool-department", occurredAt: at(17),
      participantId: "reception", name: "update_variables", status: "completed",
      request: { section: "service_request", department: "Front desk" }, response: { updated: true } } });
  const model = { type: "model", toolCallId: "tool-desk" } as const;
  timeline.push({ kind: "tool-call", id: "desk-handoff", revision: 1,
    value: { id: "desk-handoff", toolCallId: model.toolCallId, occurredAt: at(19),
      participantId: "reception", name: "transfer", status: "completed",
      request: { participant: "front_desk" }, response: { transferred: true } } });
  transfer(20, "started", "Front desk", model);
  transfer(25, "completed", "Front desk", model);
  say(38, "front_desk", "Reception can connect you with billing. I'll send you back.");
  const staff = { type: "dtmf", key: "9", pressedBy: "front_desk", eventId: "dtmf-003" } as const;
  press(42, staff.key, staff.pressedBy, staff.eventId, { status: "applied", action: "Transfer to Reception agent" });
  transfer(43, "started", "Reception agent", staff);
  transfer(46, "completed", "Reception agent", staff);
  say(50, "reception", "For billing, press 6.");
  press(55, "8", "caller", "dtmf-004", { status: "ignored", reason: "no_matching_action" });
  const caller = { type: "dtmf", key: "6", pressedBy: "caller", eventId: "dtmf-005" } as const;
  press(58, caller.key, caller.pressedBy, caller.eventId, { status: "failed",
    action: "Transfer to Billing agent", reason: "Billing agent did not become ready in time." });
  transfer(59, "started", "Billing agent", caller);
  transfer(89, "failed", "Billing agent", caller);

  const people: Participant[] = [
    { ...base.participants[0].value, id: "caller", connection: { kind: "phone", phoneNumber: "+12025550114" }, capabilities: [] },
    { ...base.participants[1].value, id: "reception", name: "Reception agent", systemPrompt: null,
      transferPolicies: [{ name: "Front desk", description: "Staff assistance" }, { name: "Billing agent", description: "Billing questions" }],
      tools: [{ name: "update_variables", description: "Save service request details." },
        { name: "transfer", description: "Connect the caller to another participant." }] },
    { ...base.participants[0].value, role: "human", id: "front_desk", name: "Front desk",
      connection: { kind: "phone", phoneNumber: "+12025550115" }, capabilities: [] },
    { ...base.participants[1].value, id: "billing", name: "Billing agent", state: "inactive",
      systemPrompt: null, transferPolicies: [], tools: [] },
  ];
  return {
    ...base, timeline, participants: people.map(value => ({ id: value.id, revision: 1, value })),
    metrics: base.metrics.filter(metric => metric.value.scope.kind === "room"),
    variables: { state: "available", value: { revision: 2, source: "model", eventId: "tool-department",
      sections: { service_request: {
        revision: 2,
        value: { callback_requested: true, department: "Front desk" },
        properties: [
          { path: ["callback_requested"], lastSetter: { source: "dtmf", eventId: "dtmf-002", conversationItemId: "dtmf-002" } },
          { path: ["department"], lastSetter: { source: "model", eventId: "tool-department", conversationItemId: "save-department" } },
          { path: ["case_number"], lastSetter: null },
        ],
      } },
    } },
  };
}
