import { expect, test } from "vitest";
import { parseVariableProperties, parseVariableUpdate, parseTransferTrigger } from "../src/callProvenance.js";

test("decodes the scoped transfer target and declared variable paths", () => {
  expect(parseTransferTrigger({ type: "model", tool_call_id: "invocation", conversation_item_id: "card" }))
    .toEqual({ type: "model", toolCallId: "invocation", conversationItemId: "card" });
  expect(parseTransferTrigger({ type: "entry", reason: "opening_completed" }))
    .toEqual({ type: "entry", reason: "opening_completed" });
  expect(parseTransferTrigger({ type: "entry", reason: "key_wait_elapsed" }))
    .toEqual({ type: "entry", reason: "key_wait_elapsed" });
  expect(parseVariableProperties([{ path: ["nested", "field"], last_setter: {
    source: "dtmf", event_id: "press", conversation_item_id: "fact",
  } }, { path: ["unset"], last_setter: null }])).toEqual([
    { path: ["nested", "field"], lastSetter: { source: "dtmf", eventId: "press", conversationItemId: "fact" } },
    { path: ["unset"], lastSetter: null },
  ]);
});

const requestId = "84c6848e-dab5-4807-92e2-d38fb3b41cdb";
const change = { source: "data_request", request_id: requestId, event_id: "received", global_revision: 3, success: false,
  changes: { crm: [{ path: ["found"], value: false }], profile: [{ path: ["tier.name"], value: "gold" },
    { path: ["tier", "name"], value: null }] } };

test("decodes a negative response with literal and nested leaves, and an API update without an outcome", () => {
  expect(parseVariableUpdate(change)).toEqual({ source: "data_request", requestId, eventId: "received",
    globalRevision: 3, success: false, changes: change.changes });
  expect(parseVariableUpdate({ source: "api", event_id: "edit", global_revision: 4, changes: { crm: [] } }))
    .toEqual({ source: "api", eventId: "edit", globalRevision: 4, changes: { crm: [] } });
  for (const source of ["data_request", "api"]) {
    expect(parseVariableProperties([{ path: ["found"], last_setter: {
      source, event_id: "received", conversation_item_id: "response",
    } }])).toEqual([{ path: ["found"], lastSetter: { source, eventId: "received", conversationItemId: "response" } }]);
    expect(() => parseTransferTrigger({ type: source, tool_call_id: "action" })).toThrow();
  }
});

test.each([
  { source: "model" }, { source: "api" }, { success: "false" }, { success: null }, { request_id: "" },
  { request_id: "invalid" }, { global_revision: 0 }, { global_revision: 1.5 }, { event_id: "" },
  { changes: {} }, { changes: { crm: [{ path: [], value: "none" }] } },
  { changes: { crm: [{ path: ["flag"] }] } }, { changes: { crm: [{ path: ["flag"], value: [NaN] }] } },
])("rejects malformed or contradictory response provenance %j", patch => {
  expect(() => parseVariableUpdate({ ...change, ...patch })).toThrow(TypeError);
});

test("distinguishes an engine reset from a filtered decision", () => {
  const hidden = { ...change, success: undefined };
  expect(parseVariableUpdate(hidden)).not.toHaveProperty("decisionCleared");
  expect(parseVariableUpdate({ ...hidden, decision_cleared: true })).toMatchObject({ decisionCleared: true });
  expect(() => parseVariableUpdate({ ...change, decision_cleared: true })).toThrow(TypeError);
});
