import { expect, test } from "vitest";
import { openedVoiceSelection } from "./voice-summaries";
import { validateSource } from "./validation";
import type { FlowSource } from "./types";

const tts = { provider: "morse", model: "morse" };
const stt = { provider: "morse", model: "morse" };
const llm = { provider: "fixture", model: "test" };

function base(): FlowSource {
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
  const source = base();
  expect(openedVoiceSelection(source, ["participants", "specialist", "capabilities", "text_to_speech"], "text_to_speech")).toEqual(tts);
});

test("transfer-admitted human override resolves instead of the call voice", () => {
  const source = base();
  const override = { provider: "deepgram", model: "flux", options: { voice: "custom" } };
  const human = source.participants.specialist;
  if (human?.type !== "human") throw new Error("expected human");
  human.capabilities = { text_to_speech: override };
  expect(openedVoiceSelection(source, ["participants", "specialist", "capabilities", "text_to_speech"], "text_to_speech")).toEqual(override);
});

test("initial caller and outgoing callee get no briefing voice summary", () => {
  const incoming = base();
  expect(openedVoiceSelection(incoming, ["participants", "caller", "capabilities", "text_to_speech"], "text_to_speech")).toBeUndefined();
  const outgoing: FlowSource = {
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
  const source = base();
  source.defaults = { model_type: "llm", capabilities: { model_inference: llm, speech_to_text: stt } };
  const issues = validateSource(source);
  expect(issues).toContainEqual(expect.objectContaining({
    code: "missing_model_selection",
    path: ["defaults", "capabilities", "text_to_speech"],
    reason: "specialist needs a briefing voice. Choose Text-to-Speech on this participant or in Call settings → Models.",
  }));
});

test("human speech-to-speech stays rejected", () => {
  const source = base();
  const human = source.participants.specialist;
  if (human?.type !== "human") throw new Error("expected human");
  human.capabilities = { speech_to_speech: { provider: "google", model: "custom-sts" } };
  const issues = validateSource(source);
  expect(issues.some((issue) => JSON.stringify(issue.path).includes("specialist") && JSON.stringify(issue).includes("speech-to-speech"))).toBe(true);
});
