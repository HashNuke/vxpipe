import { expect, test } from "vitest";
import { agentModelMode, selectedAgentModelMode, setAgentModelMode } from "./agent-models";
import { defaultAgentModelMode, setDefaultAgentModelMode } from "./default-agent-models";
import { openedVoiceSelection, summaryMatchesSelection } from "./voice-summaries";
import { applyJson } from "./json-edits";
import { parseSource, serializeSource } from "./source";
import { validateSource } from "./validation";
import { modelCatalogFixture } from "../modelCatalogFixtures";
import type { FlowSource, SourceDocument } from "./types";

function documentFor(source: FlowSource): SourceDocument {
  return { readOnly: false, source: structuredClone(source) };
}

const llmSelection = { provider: "google", model: "gemini-2.5-flash" };
const ttsSelection = { provider: "deepgram", model: "flux", options: { voice: "custom-tts" }, credential_name: "office" };
const stsSelection = { provider: "google", model: "custom-sts", options: { voice: "custom-sts-voice" }, credential_name: "other" };
const sttSelection = { provider: "morse", model: "morse" };

test("defaultAgentModelMode reads defaults.model_type, not the stored capabilities", () => {
  const speechDefaults: FlowSource = { schema_version: "20261128.01", participants: {}, defaults: { model_type: "speech_to_speech", capabilities: { model_inference: llmSelection } } };
  const llmDefaults: FlowSource = { schema_version: "20261128.01", participants: {}, defaults: { model_type: "llm", capabilities: { speech_to_speech: stsSelection } } };
  expect(defaultAgentModelMode(speechDefaults)).toBe("speech_to_speech");
  expect(defaultAgentModelMode(llmDefaults)).toBe("llm");
});

test("selectedAgentModelMode returns inherit when no explicit participant type, even with stored capabilities", () => {
  expect(selectedAgentModelMode({ type: "agent", prompt: "x", capabilities: { speech_to_speech: stsSelection } })).toBe("inherit");
  expect(selectedAgentModelMode({ type: "agent", prompt: "x", capabilities: { model_inference: llmSelection } })).toBe("inherit");
  expect(selectedAgentModelMode({ type: "agent", prompt: "x", model_type: "llm", capabilities: { speech_to_speech: stsSelection } })).toBe("llm");
});

test("agentModelMode inherits defaults.model_type, not defaults capabilities", () => {
  const source: FlowSource = {
    schema_version: "20261128.01",
    defaults: { model_type: "speech_to_speech", capabilities: { model_inference: llmSelection } },
    participants: { intake: { type: "agent", prompt: "x" } },
  };
  expect(agentModelMode(source, "intake")).toBe("speech_to_speech");
  const llmSource: FlowSource = {
    schema_version: "20261128.01",
    defaults: { model_type: "llm", capabilities: { speech_to_speech: stsSelection } },
    participants: { intake: { type: "agent", prompt: "x" } },
  };
  expect(agentModelMode(llmSource, "intake")).toBe("llm");
});

test("setDefaultAgentModelMode preserves every stored selection and only fills the new path", () => {
  const source: FlowSource = {
    schema_version: "20261128.01",
    defaults: {
      model_type: "llm",
      capabilities: { model_inference: llmSelection, text_to_speech: ttsSelection, speech_to_text: sttSelection },
    },
    participants: {
      intake: { type: "agent", prompt: "x" },
      reviewer: { type: "agent", prompt: "y", model_type: "llm", capabilities: { text_to_speech: ttsSelection } },
    },
  };
  const next = setDefaultAgentModelMode(documentFor(source), "speech_to_speech", modelCatalogFixture).source;
  expect(next.defaults?.model_type).toBe("speech_to_speech");
  // Every prior default survives the switch.
  expect(next.defaults?.capabilities?.model_inference).toEqual(llmSelection);
  expect(next.defaults?.capabilities?.text_to_speech).toEqual(ttsSelection);
  expect(next.defaults?.capabilities?.speech_to_text).toEqual(sttSelection);
  // The new path is filled when absent.
  expect(next.defaults?.capabilities?.speech_to_speech).toMatchObject({ provider: expect.any(String), model: expect.any(String) });
  // Agents are untouched: no type pinning, no copied defaults.
  expect(next.participants.intake).toEqual(source.participants.intake);
  expect(next.participants.reviewer).toEqual(source.participants.reviewer);
});

test("setDefaultAgentModelMode keeps an existing new-path selection and never deletes", () => {
  const source: FlowSource = {
    schema_version: "20261128.01",
    defaults: { model_type: "speech_to_speech", capabilities: { speech_to_speech: stsSelection, model_inference: llmSelection } },
    participants: { intake: { type: "agent", prompt: "x" } },
  };
  const next = setDefaultAgentModelMode(documentFor(source), "llm", modelCatalogFixture).source;
  expect(next.defaults?.capabilities?.speech_to_speech).toEqual(stsSelection);
  expect(next.defaults?.capabilities?.model_inference).toEqual(llmSelection);
  expect(next.defaults?.capabilities?.text_to_speech).toMatchObject({ provider: expect.any(String) });
});

test("setAgentModelMode keeps every stored selection when switching type, including Inherit", () => {
  const source: FlowSource = {
    schema_version: "20261128.01",
    defaults: { model_type: "llm", capabilities: { model_inference: llmSelection, text_to_speech: ttsSelection, speech_to_text: sttSelection } },
    participants: {
      intake: {
        type: "agent",
        prompt: "x",
        capabilities: {
          model_inference: { provider: "google", model: "override-llm" },
          text_to_speech: { provider: "deepgram", model: "flux", options: { voice: "distinct" }, credential_name: "distinct" },
          speech_to_speech: stsSelection,
          speech_to_text: sttSelection,
        },
      },
    },
  };
  const toSts = setAgentModelMode(documentFor(source), "intake", "speech_to_speech").source;
  const intakeSts = toSts.participants.intake;
  if (intakeSts?.type !== "agent") throw new Error("expected agent");
  expect(intakeSts.model_type).toBe("speech_to_speech");
  expect(intakeSts.capabilities).toEqual(source.participants.intake && (source.participants.intake as { capabilities: unknown }).capabilities);

  const toLlm = setAgentModelMode(documentFor(toSts), "intake", "llm").source;
  const intakeLlm = toLlm.participants.intake;
  if (intakeLlm?.type !== "agent") throw new Error("expected agent");
  expect(intakeLlm.capabilities).toEqual(intakeSts.capabilities);

  const toInherit = setAgentModelMode(documentFor(toLlm), "intake", "inherit").source;
  const intakeInherit = toInherit.participants.intake;
  if (intakeInherit?.type !== "agent") throw new Error("expected agent");
  expect(intakeInherit).not.toHaveProperty("model_type");
  expect(intakeInherit.capabilities).toEqual(intakeSts.capabilities);
});

test("setAgentModelMode writes only the type without catalog access on an incomplete draft", () => {
  const source: FlowSource = {
    schema_version: "20261128.01",
    incoming_call: { caller: "caller", handled_by: "assistant" },
    defaults: { model_type: "llm", capabilities: { model_inference: llmSelection } },
    participants: {
      caller: { type: "human", connection: { service: "web", mode: "receive", admission: "start_call" } },
      assistant: {
        type: "agent",
        prompt: "Help the caller schedule an appointment. Ask which date and time they prefer, confirm the details, and transfer to the specialist when needed.",
      },
    },
  };
  const snapshot = structuredClone(source);
  // No recommended models are available: an empty catalog must still allow the switch.
  const toSts = setAgentModelMode(documentFor(source), "assistant", "speech_to_speech").source;
  const switched = toSts.participants.assistant;
  if (switched?.type !== "agent") throw new Error("expected agent");
  expect(switched.model_type).toBe("speech_to_speech");
  expect(switched).not.toHaveProperty("capabilities");
  expect(toSts.defaults).toEqual(snapshot.defaults);
  // A temporarily incomplete path is a draft issue at the effective path, not a thrown error.
  expect(validateSource(toSts)).toContainEqual(expect.objectContaining({
    code: "missing_model_selection",
    path: ["defaults", "capabilities", "speech_to_speech"],
  }));
  // Exact reload through the editor JSON parser preserves the incomplete draft.
  const reloaded = parseSource(serializeSource(documentFor(toSts))).source;
  expect(reloaded).toEqual(toSts);
  // The JSON apply entry point accepts the temporarily incomplete draft.
  expect(applyJson(documentFor(source), serializeSource(documentFor(toSts))).source).toEqual(toSts);
  // Switching back to Inherit restores the original authored data.
  const back = setAgentModelMode(documentFor(reloaded), "assistant", "inherit").source;
  expect(back).toEqual(snapshot);
});

test("switching call and participant types twice round-trips every stored selection", () => {
  const prompt =
    "Help the caller schedule an appointment with extra context and pause with @tool:pause whenever they need a moment before continuing with dates.";
  const mentionStart = new TextEncoder().encode(prompt.slice(0, prompt.indexOf("@tool:pause"))).length;
  const source: FlowSource = {
    schema_version: "20261128.01",
    incoming_call: { caller: "caller", handled_by: "intake" },
    defaults: {
      model_type: "llm",
      capabilities: {
        model_inference: llmSelection,
        text_to_speech: ttsSelection,
        speech_to_text: sttSelection,
        speech_to_speech: stsSelection,
        decisions: { provider: "fixture", model: "fixture" },
      },
    },
    participants: {
      caller: { type: "human", connection: { service: "web", mode: "receive", admission: "start_call" } },
      intake: {
        type: "agent",
        prompt,
        model_type: "llm",
        capabilities: {
          text_to_speech: { provider: "deepgram", model: "flux", options: { voice: "distinct" }, credential_name: "distinct" },
          speech_to_speech: stsSelection,
        },
        tools: { pause: { type: "platform", tool: "idle" } },
        prompt_mentions: [{
          start: mentionStart,
          end: mentionStart + "@tool:pause".length,
          text: "@tool:pause",
          kind: "tool",
          tool_ref: "pause",
          target: { type: "platform", tool: "idle" },
        }],
        guardrails: { before_turn: [{ question: "Is this relevant?", required_answer: "yes" }] },
      },
    },
  };
  const snapshot = structuredClone(source);
  const distinctVoice = { provider: "deepgram", model: "flux", options: { voice: "distinct" }, credential_name: "distinct" };

  // The LLM draft is valid: no missing selections, guardrails and idle mentions allowed.
  expect(validateSource(source).filter((issue) => issue.code === "missing_model_selection")).toEqual([]);
  expect(validateSource(source).filter((issue) => issue.path.includes("guardrails"))).toEqual([]);
  expect(validateSource(source).filter((issue) => issue.path.includes("prompt_mentions"))).toEqual([]);

  // Switch the call and then the participant on the same resulting document.
  let document = documentFor(source);
  document = setDefaultAgentModelMode(document, "speech_to_speech", modelCatalogFixture);
  expect(document.source.defaults?.model_type).toBe("speech_to_speech");
  expect(document.source.defaults?.capabilities).toEqual(snapshot.defaults?.capabilities);
  expect(document.source.participants.intake).toEqual(snapshot.participants.intake);
  document = setAgentModelMode(document, "intake", "speech_to_speech");
  const intakeSts = document.source.participants.intake;
  if (intakeSts?.type !== "agent") throw new Error("expected agent");
  expect(intakeSts.model_type).toBe("speech_to_speech");
  expect(intakeSts.capabilities).toEqual(snapshot.participants.intake?.type === "agent" ? snapshot.participants.intake.capabilities : undefined);

  // The native draft round-trips through the editor JSON parser.
  const reloaded = parseSource(serializeSource(document)).source;
  expect(reloaded).toEqual(document.source);

  // The native path rejects the same guardrails and idle mention the LLM path allows.
  expect(validateSource(document.source).map((issue) => issue.path)).toContainEqual(
    ["participants", "intake", "guardrails", "before_turn"],
  );
  expect(validateSource(document.source).map((issue) => issue.path)).toContainEqual(
    ["participants", "intake", "prompt_mentions", "0", "target"],
  );

  // Voice summaries are active-only: the dormant TTS override has no effective summary.
  expect(openedVoiceSelection(document.source, ["participants", "intake", "capabilities", "text_to_speech"], "text_to_speech")).toBeUndefined();
  expect(openedVoiceSelection(document.source, ["participants", "intake", "capabilities", "speech_to_speech"], "speech_to_speech")).toEqual(stsSelection);
  // The credential-scoped lookup matches only the full provider, credential and voice identity.
  expect(summaryMatchesSelection(
    { id: "custom-sts-voice", name: "Custom", attributes: [], provider: "google", credential_name: "other" },
    { provider: "google", credential_name: "other", voiceId: "custom-sts-voice" },
  )).toBe(true);
  expect(summaryMatchesSelection(
    { id: "custom-sts-voice", name: "Custom", attributes: [], provider: "google", credential_name: "wrong" },
    { provider: "google", credential_name: "other", voiceId: "custom-sts-voice" },
  )).toBe(false);

  // Switching back on the same document restores every stored selection, including the distinct voice.
  document = setAgentModelMode(document, "intake", "llm");
  document = setDefaultAgentModelMode(document, "llm", modelCatalogFixture);
  expect(document.source.defaults?.capabilities).toEqual(snapshot.defaults?.capabilities);
  const intakeLlm = document.source.participants.intake;
  if (intakeLlm?.type !== "agent") throw new Error("expected agent");
  expect(intakeLlm.capabilities?.text_to_speech).toEqual(distinctVoice);
  expect(document.source).toEqual(snapshot);
  expect(validateSource(document.source).filter((issue) => issue.code === "missing_model_selection")).toEqual([]);
  // The valid draft round-trips through the editor JSON parser and the JSON apply entry point.
  expect(parseSource(serializeSource(document)).source).toEqual(snapshot);
  expect(applyJson(documentFor(snapshot), serializeSource(document)).source).toEqual(snapshot);
  // The dormant STS override stays editable but inactive while the LLM path resolves the distinct voice.
  expect(openedVoiceSelection(document.source, ["participants", "intake", "capabilities", "speech_to_speech"], "speech_to_speech")).toBeUndefined();
  expect(openedVoiceSelection(document.source, ["participants", "intake", "capabilities", "text_to_speech"], "text_to_speech")).toEqual(distinctVoice);
});

test("voice summaries resolve only the effective path while dormant overrides stay editable", () => {
  const source: FlowSource = {
    schema_version: "20261128.01",
    defaults: { model_type: "llm", capabilities: { model_inference: llmSelection, text_to_speech: ttsSelection } },
    participants: {
      intake: { type: "agent", prompt: "x", model_type: "llm", capabilities: { speech_to_speech: stsSelection } },
    },
  };
  // The STS override on an LLM agent stays stored for editing but is dormant: no effective summary.
  const stored = source.participants.intake;
  if (stored?.type !== "agent") throw new Error("expected agent");
  expect(stored.capabilities?.speech_to_speech).toEqual(stsSelection);
  expect(openedVoiceSelection(source, ["participants", "intake", "capabilities", "speech_to_speech"], "speech_to_speech")).toBeUndefined();
  // The active TTS path resolves the authored selection for credential-scoped lookup.
  expect(openedVoiceSelection(source, ["participants", "intake", "capabilities", "text_to_speech"], "text_to_speech")).toEqual(ttsSelection);
  const stsSource: FlowSource = {
    schema_version: "20261128.01",
    defaults: { model_type: "speech_to_speech", capabilities: { speech_to_speech: stsSelection } },
    participants: {
      intake: { type: "agent", prompt: "x", model_type: "speech_to_speech", capabilities: { text_to_speech: ttsSelection } },
    },
  };
  expect(openedVoiceSelection(stsSource, ["participants", "intake", "capabilities", "speech_to_speech"], "speech_to_speech")).toEqual(stsSelection);
  expect(openedVoiceSelection(stsSource, ["participants", "intake", "capabilities", "text_to_speech"], "text_to_speech")).toBeUndefined();
  // An inheriting agent follows the call type: dormant kinds have no effective summary.
  const inherited: FlowSource = {
    schema_version: "20261128.01",
    defaults: { model_type: "llm", capabilities: { model_inference: llmSelection, text_to_speech: ttsSelection } },
    participants: {
      intake: { type: "agent", prompt: "x", capabilities: { speech_to_speech: stsSelection } },
    },
  };
  expect(openedVoiceSelection(inherited, ["participants", "intake", "capabilities", "speech_to_speech"], "speech_to_speech")).toBeUndefined();
  expect(openedVoiceSelection(inherited, ["participants", "intake", "capabilities", "text_to_speech"], "text_to_speech")).toEqual(ttsSelection);
  // Switching only the type flips the effective summary without touching stored selections.
  const switched = setAgentModelMode({ readOnly: false, source: structuredClone(inherited) }, "intake", "speech_to_speech").source;
  const agent = switched.participants.intake;
  if (agent?.type !== "agent") throw new Error("expected agent");
  expect(agent.capabilities?.speech_to_speech).toEqual(stsSelection);
  expect(openedVoiceSelection(switched, ["participants", "intake", "capabilities", "speech_to_speech"], "speech_to_speech")).toEqual(stsSelection);
  expect(openedVoiceSelection(switched, ["participants", "intake", "capabilities", "text_to_speech"], "text_to_speech")).toBeUndefined();
});
