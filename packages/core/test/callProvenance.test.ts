import { expect, test } from "vitest";
import { parseVariableProperties, parseTransferTrigger } from "../src/callProvenance.js";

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
