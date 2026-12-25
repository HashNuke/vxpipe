import { expect, test } from "vitest";
import { openedVoiceSelection } from "./voice-summaries";
import { validateSource } from "./validation";
import type { FlowDefinition } from "./types";

const tts = { provider: "morse", model: "morse" };
const stt = { provider: "morse", model: "morse" };
const llm = { provider: "fixture", model: "test" };

function base(): FlowDefinition {
  return {
    schema_version: "20261128.01",
    incoming_call: { caller: "caller", handled_by: "assistant" },
    defaults: { model_type: "llm", capabilities: { model_inference: llm, text_to_speech: tts, speech_to_text: stt } },
    participants: {
      caller: { type: "human", connection: { service: "web", mode: "receive", admission: "start_call" } },
      assistant: {
        type: "agent",
        prompt: "Help the caller schedule an appointment. Ask which date and time they prefer, confirm the details, and transfer to the specialist when needed.",
        transfers: ["specialist"],
      },
      specialist: { type: "human", connection: { service: "web", mode: "receive", admission: "transfer" } },
    },
  };
}

test("transfer-admitted human inherits the call briefing voice in summaries", () => {
  const flowDefinition = base();
  expect(openedVoiceSelection(flowDefinition, ["participants", "specialist", "capabilities", "text_to_speech"], "text_to_speech")).toEqual(tts);
});

test("transfer-admitted human override resolves instead of the call voice", () => {
  const flowDefinition = base();
  const override = { provider: "deepgram", model: "flux", options: { voice: "custom" } };
  const human = flowDefinition.participants.specialist;
  if (human?.type !== "human") throw new Error("expected human");
  human.capabilities = { text_to_speech: override };
  expect(openedVoiceSelection(flowDefinition, ["participants", "specialist", "capabilities", "text_to_speech"], "text_to_speech")).toEqual(override);
});

test("initial caller and outgoing callee get no briefing voice summary", () => {
  const incoming = base();
  expect(openedVoiceSelection(incoming, ["participants", "caller", "capabilities", "text_to_speech"], "text_to_speech")).toBeUndefined();
  const outgoing: FlowDefinition = {
    schema_version: "20261128.01",
    outgoing_call: { callee: "callee", handled_by: "assistant" },
    defaults: { model_type: "llm", capabilities: { model_inference: llm, text_to_speech: tts } },
    participants: {
      callee: { type: "human", connection: { service: "phone", mode: "dial", admission: "start_call", number: "+15550001000" } },
      assistant: {
        type: "agent",
        prompt: "Help the caller schedule an appointment. Ask which date and time they prefer, confirm the details, and transfer to the specialist when needed.",
      },
    },
  };
  expect(openedVoiceSelection(outgoing, ["participants", "callee", "capabilities", "text_to_speech"], "text_to_speech")).toBeUndefined();
});

test("missing briefing voice is a draft issue naming the participant and both fixes", () => {
  const flowDefinition = base();
  flowDefinition.defaults = { model_type: "llm", capabilities: { model_inference: llm, speech_to_text: stt } };
  const issues = validateSource(flowDefinition);
  expect(issues).toContainEqual(expect.objectContaining({
    code: "missing_model_selection",
    path: ["defaults", "capabilities", "text_to_speech"],
    reason: "specialist needs a briefing voice. Choose Text-to-Speech on this agent or in Call settings → Models.",
  }));
});

test("human speech-to-speech stays rejected", () => {
  const flowDefinition = base();
  const human = flowDefinition.participants.specialist;
  if (human?.type !== "human") throw new Error("expected human");
  human.capabilities = { speech_to_speech: { provider: "google", model: "custom-sts" } };
  const issues = validateSource(flowDefinition);
  expect(issues.some((issue) => JSON.stringify(issue.path).includes("specialist") && JSON.stringify(issue).includes("speech-to-speech"))).toBe(true);
});

test("primary and backup need briefing voices only if also used by a screened route", () => {
  const flowDefinition = base();
  delete flowDefinition.participants.assistant;
  flowDefinition.defaults = { model_type: "llm", capabilities: {} };
  flowDefinition.incoming_call = { caller: "caller", handled_by: "specialist", phone_handler: { fallback: "backup" } };
  for (const [key, number] of [["specialist", "+15550001010"], ["backup", "+15550001011"]] as const) {
    flowDefinition.participants[key] = { type: "human", connection: { service: "phone", mode: "dial", number, caller_id: { type: "number", number: "+15550001001" } } };
  }
  const missing = () => validateSource(flowDefinition).filter(issue => issue.reason.includes("briefing voice")).map(issue => issue.reason.split(" ")[0]);
  expect(missing()).toEqual([]);
  flowDefinition.participants.assistant = base().participants.assistant!;
  expect(missing()).toEqual(["specialist"]);
  flowDefinition.participants.__entry__ = { type: "entry", keypad_actions: { caller: { "2": {type: "transfer", participant: "backup"} } } };
  expect(missing()).toEqual(["specialist", "backup"]);
  delete flowDefinition.participants.__entry__;
  flowDefinition.transfer_policy = { recovery_destination: "backup" };
  expect(missing()).toEqual(["specialist", "backup"]);
});
