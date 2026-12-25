import { expect, test } from "vitest";
import {
  canonicalParticipantName,
  effectiveParticipantName,
  nextParticipantKey,
  uniqueParticipantName,
} from "./participant-names";
import type { FlowDefinition } from "./types";

function flowDefinition(participants: FlowDefinition["participants"], sequence?: number): FlowDefinition {
  return {
    schema_version: "20261128.01",
    defaults: { model_type: "llm", capabilities: {
      model_inference: { provider: "fixture", model: "test" },
      text_to_speech: { provider: "morse", model: "morse" },
      speech_to_text: { provider: "morse", model: "morse" },
    } },
    incoming_call: { caller: "p1", handled_by: "p2" },
    ...(sequence === undefined ? {} : { participant_key_sequence: sequence }),
    participants,
  };
}

test("effective names fall back to the ref and stay identifiable when dangling", () => {
  const flow = flowDefinition({
    p1: { type: "human", name: "Caller", connection: { service: "web", mode: "receive", admission: "start_call" } },
    p2: { type: "agent", prompt: "Help." },
  });
  expect(effectiveParticipantName(flow, "p1")).toBe("Caller");
  expect(effectiveParticipantName(flow, "p2")).toBe("p2");
  expect(effectiveParticipantName(flow, "missing")).toBe("missing");
});

test("dangling reserved keys resolve to the literal ref, not the prototype", () => {
  const flow = flowDefinition({
    p1: { type: "human", name: "Caller", connection: { service: "web", mode: "receive", admission: "start_call" } },
  });
  expect(effectiveParticipantName(flow, "constructor")).toBe("constructor");
  expect(effectiveParticipantName(flow, "__proto__")).toBe("__proto__");
});

test("canonical names trim and normalize before comparison", () => {
  expect(canonicalParticipantName("  Billing desk  ")).toBe("Billing desk");
  expect(canonicalParticipantName("e\u0301")).toBe("é");
});

test("numbered keys preserve holes and advance the retained sequence", () => {
  const flow = flowDefinition({
    p1: { type: "human", connection: { service: "web", mode: "receive", admission: "start_call" } },
    p3: { type: "agent", prompt: "Help." },
  }, 3);
  expect(nextParticipantKey(flow)).toEqual({ key: "p4", sequence: 4 });
});

test("allocation bootstraps from occupied numbered refs without a stored sequence", () => {
  const flow = flowDefinition({
    caller: { type: "human", connection: { service: "web", mode: "receive", admission: "start_call" } },
    p2: { type: "agent", prompt: "Help." },
  });
  expect(nextParticipantKey(flow)).toEqual({ key: "p3", sequence: 3 });
});

test("default names avoid every effective name in the flow", () => {
  const flow = flowDefinition({
    p1: { type: "human", name: "Caller", connection: { service: "web", mode: "receive", admission: "start_call" } },
    p2: { type: "agent", name: "Agent", prompt: "Help." },
    p3: { type: "agent", name: "Agent 2", prompt: "Help." },
  });
  expect(uniqueParticipantName(flow, "Agent")).toBe("Agent 3");
  expect(uniqueParticipantName(flow, "Caller")).toBe("Caller 2");
});

test("number-shaped imported keys above the generator range do not exhaust numbering", () => {
  const flow = flowDefinition({ p9007199254740992: { type: "agent", prompt: "Imported." } });
  expect(nextParticipantKey(flow)).toEqual({ key: "p1", sequence: 1 });
});
