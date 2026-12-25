import { expect, test } from "vitest";
import { agentModelMode, selectedAgentModelMode, setAgentModelMode } from "./agent-models";
import { defaultAgentModelMode, setDefaultAgentModelMode } from "./default-agent-models";
import { openedVoiceSelection, summaryMatchesSelection } from "./voice-summaries";
import { applyJson } from "./json-edits";
import { parseSource, serializeSource } from "./source";
import { validateSource } from "./validation";
import { modelCatalogFixture } from "../modelCatalogFixtures";
import type { FlowDefinition, SourceDocument } from "./types";

function documentFor(flowDefinition: FlowDefinition): SourceDocument {
  return { readOnly: false, flowDefinition: structuredClone(flowDefinition) };
}

const llmSelection = { provider: "google", model: "gemini-2.5-flash" };
const ttsSelection = { provider: "deepgram", model: "flux", options: { voice: "custom-tts" }, credential_name: "office" };
const stsSelection = { provider: "google", model: "custom-sts", options: { voice: "custom-sts-voice" }, credential_name: "other" };
const sttSelection = { provider: "morse", model: "morse" };

test("defaultAgentModelMode reads defaults.model_type, not the stored capabilities", () => {
  const speechDefaults: FlowDefinition = { schema_version: "20261128.01", participants: {}, defaults: { model_type: "speech_to_speech", capabilities: { model_inference: llmSelection } } };
  const llmDefaults: FlowDefinition = { schema_version: "20261128.01", participants: {}, defaults: { model_type: "llm", capabilities: { speech_to_speech: stsSelection } } };
  expect(defaultAgentModelMode(speechDefaults)).toBe("speech_to_speech");
  expect(defaultAgentModelMode(llmDefaults)).toBe("llm");
});

test("selectedAgentModelMode returns inherit when no explicit participant type, even with stored capabilities", () => {
  expect(selectedAgentModelMode({ type: "agent", prompt: "x", capabilities: { speech_to_speech: stsSelection } })).toBe("inherit");
  expect(selectedAgentModelMode({ type: "agent", prompt: "x", capabilities: { model_inference: llmSelection } })).toBe("inherit");
  expect(selectedAgentModelMode({ type: "agent", prompt: "x", model_type: "llm", capabilities: { speech_to_speech: stsSelection } })).toBe("llm");
});

test("agentModelMode inherits defaults.model_type, not defaults capabilities", () => {
  const flowDefinition: FlowDefinition = {
    schema_version: "20261128.01",
    defaults: { model_type: "speech_to_speech", capabilities: { model_inference: llmSelection } },
    participants: { intake: { type: "agent", prompt: "x" } },
  };
  expect(agentModelMode(flowDefinition, "intake")).toBe("speech_to_speech");
  const llmSource: FlowDefinition = {
    schema_version: "20261128.01",
    defaults: { model_type: "llm", capabilities: { speech_to_speech: stsSelection } },
    participants: { intake: { type: "agent", prompt: "x" } },
  };
  expect(agentModelMode(llmSource, "intake")).toBe("llm");
});

test("setDefaultAgentModelMode preserves every stored selection and only fills the new path", () => {
  const flowDefinition: FlowDefinition = {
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
  const next = setDefaultAgentModelMode(documentFor(flowDefinition), "speech_to_speech", modelCatalogFixture).flowDefinition;
  expect(next.defaults?.model_type).toBe("speech_to_speech");
  // Every prior default survives the switch.
  expect(next.defaults?.capabilities?.model_inference).toEqual(llmSelection);
  expect(next.defaults?.capabilities?.text_to_speech).toEqual(ttsSelection);
  expect(next.defaults?.capabilities?.speech_to_text).toEqual(sttSelection);
  // The new path is filled when absent.
  expect(next.defaults?.capabilities?.speech_to_speech).toMatchObject({ provider: expect.any(String), model: expect.any(String) });
  // Agents are untouched: no type pinning, no copied defaults.
  expect(next.participants.intake).toEqual(flowDefinition.participants.intake);
  expect(next.participants.reviewer).toEqual(flowDefinition.participants.reviewer);
});

test("setDefaultAgentModelMode keeps an existing new-path selection and never deletes", () => {
  const flowDefinition: FlowDefinition = {
    schema_version: "20261128.01",
    defaults: { model_type: "speech_to_speech", capabilities: { speech_to_speech: stsSelection, model_inference: llmSelection } },
    participants: { intake: { type: "agent", prompt: "x" } },
  };
  const next = setDefaultAgentModelMode(documentFor(flowDefinition), "llm", modelCatalogFixture).flowDefinition;
  expect(next.defaults?.capabilities?.speech_to_speech).toEqual(stsSelection);
  expect(next.defaults?.capabilities?.model_inference).toEqual(llmSelection);
  expect(next.defaults?.capabilities?.text_to_speech).toMatchObject({ provider: expect.any(String) });
});

test("setAgentModelMode keeps every stored selection when switching type, including Inherit", () => {
  const flowDefinition: FlowDefinition = {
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
  const toSts = setAgentModelMode(documentFor(flowDefinition), "intake", "speech_to_speech").flowDefinition;
  const intakeSts = toSts.participants.intake;
  if (intakeSts?.type !== "agent") throw new Error("expected agent");
  expect(intakeSts.model_type).toBe("speech_to_speech");
  expect(intakeSts.capabilities).toEqual(flowDefinition.participants.intake && (flowDefinition.participants.intake as { capabilities: unknown }).capabilities);

  const toLlm = setAgentModelMode(documentFor(toSts), "intake", "llm").flowDefinition;
  const intakeLlm = toLlm.participants.intake;
  if (intakeLlm?.type !== "agent") throw new Error("expected agent");
  expect(intakeLlm.capabilities).toEqual(intakeSts.capabilities);

  const toInherit = setAgentModelMode(documentFor(toLlm), "intake", "inherit").flowDefinition;
  const intakeInherit = toInherit.participants.intake;
  if (intakeInherit?.type !== "agent") throw new Error("expected agent");
  expect(intakeInherit).not.toHaveProperty("model_type");
  expect(intakeInherit.capabilities).toEqual(intakeSts.capabilities);
});

test("setAgentModelMode writes only the type without catalog access on an incomplete draft", () => {
  const flowDefinition: FlowDefinition = {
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
  const snapshot = structuredClone(flowDefinition);
  // No recommended models are available: an empty catalog must still allow the switch.
  const toSts = setAgentModelMode(documentFor(flowDefinition), "assistant", "speech_to_speech").flowDefinition;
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
  const reloaded = parseSource(serializeSource(documentFor(toSts))).flowDefinition;
  expect(reloaded).toEqual(toSts);
  // The JSON apply entry point accepts the temporarily incomplete draft.
  expect(applyJson(documentFor(flowDefinition), serializeSource(documentFor(toSts))).flowDefinition).toEqual(toSts);
  // Switching back to Inherit restores the original authored data.
  const back = setAgentModelMode(documentFor(reloaded), "assistant", "inherit").flowDefinition;
  expect(back).toEqual(snapshot);
});

test("switching call and participant types twice round-trips every stored selection", () => {
  const prompt =
    "Help the caller schedule an appointment with extra context and pause with @tool:pause whenever they need a moment before continuing with dates.";
  const mentionStart = new TextEncoder().encode(prompt.slice(0, prompt.indexOf("@tool:pause"))).length;
  const flowDefinition: FlowDefinition = {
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
  const snapshot = structuredClone(flowDefinition);
  const distinctVoice = { provider: "deepgram", model: "flux", options: { voice: "distinct" }, credential_name: "distinct" };

  // The LLM draft is valid: no missing selections, guardrails and idle mentions allowed.
  expect(validateSource(flowDefinition).filter((issue) => issue.code === "missing_model_selection")).toEqual([]);
  expect(validateSource(flowDefinition).filter((issue) => issue.path.includes("guardrails"))).toEqual([]);
  expect(validateSource(flowDefinition).filter((issue) => issue.path.includes("prompt_mentions"))).toEqual([]);

  // Switch the call and then the participant on the same resulting document.
  let document = documentFor(flowDefinition);
  document = setDefaultAgentModelMode(document, "speech_to_speech", modelCatalogFixture);
  expect(document.flowDefinition.defaults?.model_type).toBe("speech_to_speech");
  expect(document.flowDefinition.defaults?.capabilities).toEqual(snapshot.defaults?.capabilities);
  expect(document.flowDefinition.participants.intake).toEqual(snapshot.participants.intake);
  document = setAgentModelMode(document, "intake", "speech_to_speech");
  const intakeSts = document.flowDefinition.participants.intake;
  if (intakeSts?.type !== "agent") throw new Error("expected agent");
  expect(intakeSts.model_type).toBe("speech_to_speech");
  expect(intakeSts.capabilities).toEqual(snapshot.participants.intake?.type === "agent" ? snapshot.participants.intake.capabilities : undefined);

  // The native draft round-trips through the editor JSON parser.
  const reloaded = parseSource(serializeSource(document)).flowDefinition;
  expect(reloaded).toEqual(document.flowDefinition);

  // The native path rejects the same guardrails and idle mention the LLM path allows.
  expect(validateSource(document.flowDefinition).map((issue) => issue.path)).toContainEqual(
    ["participants", "intake", "guardrails", "before_turn"],
  );
  expect(validateSource(document.flowDefinition).map((issue) => issue.path)).toContainEqual(
    ["participants", "intake", "prompt_mentions", "0", "target"],
  );

  // Voice summaries are active-only: the dormant TTS override has no effective summary.
  expect(openedVoiceSelection(document.flowDefinition, ["participants", "intake", "capabilities", "text_to_speech"], "text_to_speech")).toBeUndefined();
  expect(openedVoiceSelection(document.flowDefinition, ["participants", "intake", "capabilities", "speech_to_speech"], "speech_to_speech")).toEqual(stsSelection);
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
  expect(document.flowDefinition.defaults?.capabilities).toEqual(snapshot.defaults?.capabilities);
  const intakeLlm = document.flowDefinition.participants.intake;
  if (intakeLlm?.type !== "agent") throw new Error("expected agent");
  expect(intakeLlm.capabilities?.text_to_speech).toEqual(distinctVoice);
  expect(document.flowDefinition).toEqual(snapshot);
  expect(validateSource(document.flowDefinition).filter((issue) => issue.code === "missing_model_selection")).toEqual([]);
  // The valid draft round-trips through the editor JSON parser and the JSON apply entry point.
  expect(parseSource(serializeSource(document)).flowDefinition).toEqual(snapshot);
  expect(applyJson(documentFor(snapshot), serializeSource(document)).flowDefinition).toEqual(snapshot);
  // The dormant STS override stays editable but inactive while the LLM path resolves the distinct voice.
  expect(openedVoiceSelection(document.flowDefinition, ["participants", "intake", "capabilities", "speech_to_speech"], "speech_to_speech")).toBeUndefined();
  expect(openedVoiceSelection(document.flowDefinition, ["participants", "intake", "capabilities", "text_to_speech"], "text_to_speech")).toEqual(distinctVoice);
});

test("voice summaries resolve only the effective path while dormant overrides stay editable", () => {
  const flowDefinition: FlowDefinition = {
    schema_version: "20261128.01",
    defaults: { model_type: "llm", capabilities: { model_inference: llmSelection, text_to_speech: ttsSelection } },
    participants: {
      intake: { type: "agent", prompt: "x", model_type: "llm", capabilities: { speech_to_speech: stsSelection } },
    },
  };
  // The STS override on an LLM agent stays stored for editing but is dormant: no effective summary.
  const stored = flowDefinition.participants.intake;
  if (stored?.type !== "agent") throw new Error("expected agent");
  expect(stored.capabilities?.speech_to_speech).toEqual(stsSelection);
  expect(openedVoiceSelection(flowDefinition, ["participants", "intake", "capabilities", "speech_to_speech"], "speech_to_speech")).toBeUndefined();
  // The active TTS path resolves the authored selection for credential-scoped lookup.
  expect(openedVoiceSelection(flowDefinition, ["participants", "intake", "capabilities", "text_to_speech"], "text_to_speech")).toEqual(ttsSelection);
  const stsSource: FlowDefinition = {
    schema_version: "20261128.01",
    defaults: { model_type: "speech_to_speech", capabilities: { speech_to_speech: stsSelection } },
    participants: {
      intake: { type: "agent", prompt: "x", model_type: "speech_to_speech", capabilities: { text_to_speech: ttsSelection } },
    },
  };
  expect(openedVoiceSelection(stsSource, ["participants", "intake", "capabilities", "speech_to_speech"], "speech_to_speech")).toEqual(stsSelection);
  expect(openedVoiceSelection(stsSource, ["participants", "intake", "capabilities", "text_to_speech"], "text_to_speech")).toBeUndefined();
  // An inheriting agent follows the call type: dormant kinds have no effective summary.
  const inherited: FlowDefinition = {
    schema_version: "20261128.01",
    defaults: { model_type: "llm", capabilities: { model_inference: llmSelection, text_to_speech: ttsSelection } },
    participants: {
      intake: { type: "agent", prompt: "x", capabilities: { speech_to_speech: stsSelection } },
    },
  };
  expect(openedVoiceSelection(inherited, ["participants", "intake", "capabilities", "speech_to_speech"], "speech_to_speech")).toBeUndefined();
  expect(openedVoiceSelection(inherited, ["participants", "intake", "capabilities", "text_to_speech"], "text_to_speech")).toEqual(ttsSelection);
  // Switching only the type flips the effective summary without touching stored selections.
  const switched = setAgentModelMode({ readOnly: false, flowDefinition: structuredClone(inherited) }, "intake", "speech_to_speech").flowDefinition;
  const agent = switched.participants.intake;
  if (agent?.type !== "agent") throw new Error("expected agent");
  expect(agent.capabilities?.speech_to_speech).toEqual(stsSelection);
  expect(openedVoiceSelection(switched, ["participants", "intake", "capabilities", "speech_to_speech"], "speech_to_speech")).toEqual(stsSelection);
  expect(openedVoiceSelection(switched, ["participants", "intake", "capabilities", "text_to_speech"], "text_to_speech")).toBeUndefined();
});
