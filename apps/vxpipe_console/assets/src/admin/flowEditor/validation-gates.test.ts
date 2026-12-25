import { expect, test } from "vitest";
import { parseSource } from "./source";
import { validateSource } from "./validation";
import { editSource } from "./editSource";
import { applyJson } from "./json-edits";
import { createEditorState, editorReducer } from "./editor-state";
import { voiceSelectionIssues } from "./voice-validation";
import { modelCatalogFixture } from "../modelCatalogFixtures";
import { editorFixture } from "./editorFixtures";
import type { AgentParticipant, FlowDefinition } from "./types";

const intakePrompt = "Help the caller schedule an appointment. Ask which date and time they prefer, confirm the details, and transfer to the specialist when needed.";

function llmBase(overrides: Partial<AgentParticipant> = {}): FlowDefinition {
  return {
    schema_version: "20261128.01",
    incoming_call: { caller: "caller", handled_by: "intake" },
    defaults: {
      model_type: "llm",
      capabilities: {
        model_inference: { provider: "fixture", model: "test" },
        text_to_speech: { provider: "morse", model: "morse" },
        speech_to_text: { provider: "morse", model: "morse" },
      },
    },
    participants: {
      caller: { type: "human", connection: { service: "web", mode: "receive", admission: "start_call" } },
      intake: { type: "agent", prompt: intakePrompt, ...overrides },
    },
  };
}

function intakeAgent(flowDefinition: FlowDefinition): AgentParticipant {
  const intake = flowDefinition.participants.intake;
  if (intake?.type !== "agent") throw new Error("Expected an intake agent");
  return intake;
}

test("A1 editSource rejects a forged previous-schema document", () => {
  const forged = structuredClone(editorFixture);
  forged.flowDefinition.schema_version = "20261125.01";
  expect(() => editSource(forged, () => {})).toThrow(/read-only/i);
});

test("A1 validateSource reports the exact schema_version issue for historical versions", () => {
  for (const version of ["20260915.01", "20261004.01", "20261125.01"]) {
    const flowDefinition = { ...llmBase(), schema_version: version };
    const issues = validateSource(flowDefinition);
    expect(issues).toContainEqual(expect.objectContaining({ path: ["schema_version"] }));
  }
  expect(validateSource(llmBase()).filter((i) => i.path[0] === "schema_version")).toEqual([]);
});

test("A15 missing TTS for an LLM agent is a draft missing_model_selection at the effective path", () => {
  const flowDefinition = llmBase();
  delete flowDefinition.defaults?.capabilities?.text_to_speech;
  const issues = validateSource(flowDefinition);
  expect(issues).toContainEqual(expect.objectContaining({
    code: "missing_model_selection",
    path: ["defaults", "capabilities", "text_to_speech"],
  }));
});

test("A15 missing STS for an explicitly typed STS agent is a draft at the effective path", () => {
  const flowDefinition = llmBase({ model_type: "speech_to_speech" });
  flowDefinition.defaults!.model_type = "speech_to_speech";
  flowDefinition.defaults!.capabilities = { speech_to_text: { provider: "morse", model: "morse" } };
  const issues = validateSource(flowDefinition);
  expect(issues).toContainEqual(expect.objectContaining({
    code: "missing_model_selection",
    path: ["defaults", "capabilities", "speech_to_speech"],
  }));
});

test("A15 missing Decisions uses one draft classification at the call path", () => {
  const flowDefinition = llmBase({
    guardrails: { before_turn: [{ question: "Is this relevant?", required_answer: "yes" }] },
  });
  delete flowDefinition.defaults?.capabilities?.decisions;
  const issues = validateSource(flowDefinition);
  expect(issues).toContainEqual(expect.objectContaining({
    code: "missing_model_selection",
    path: ["defaults", "capabilities", "decisions"],
    reason: "intake requires decisions for guardrails.",
  }));
  expect(issues.some((i) => i.code === "decisions_required")).toBe(false);
});

test("same-path draft consumers stay distinct for overlapping agents and guardrails", () => {
  const flowDefinition = llmBase();
  flowDefinition.participants.second = {
    type: "agent",
    prompt: intakePrompt,
    guardrails: { before_turn: [{ question: "Is this relevant?", required_answer: "yes" }] },
  };
  intakeAgent(flowDefinition).guardrails = { before_turn: [{ question: "Is this relevant?", required_answer: "yes" }] };
  delete flowDefinition.defaults?.capabilities?.text_to_speech;
  delete flowDefinition.defaults?.capabilities?.decisions;
  const issues = validateSource(flowDefinition).filter((i) => i.code === "missing_model_selection");
  expect(issues.filter((i) => JSON.stringify(i.path) === JSON.stringify(["defaults", "capabilities", "text_to_speech"])).map((i) => i.reason).sort()).toEqual([
    "intake requires text_to_speech for agent replies.",
    "second requires text_to_speech for agent replies.",
  ]);
  expect(issues.filter((i) => JSON.stringify(i.path) === JSON.stringify(["defaults", "capabilities", "decisions"])).map((i) => i.reason).sort()).toEqual([
    "intake requires decisions for guardrails.",
    "second requires decisions for guardrails.",
  ]);
});

test("A15 malformed selections stay fatal invalid_flow", () => {
  const flowDefinition = llmBase();
  intakeAgent(flowDefinition).capabilities = { text_to_speech: { provider: "", model: "" } };
  const issues = validateSource(flowDefinition);
  expect(issues).toContainEqual(expect.objectContaining({ code: "invalid_flow" }));
});

test("A19 guardrail turn validation follows the explicit effective type including inheritance", () => {
  const dormantSts = llmBase({
    capabilities: { speech_to_speech: { provider: "openai", model: "gpt-live-1" } },
    guardrails: { before_turn: [{ question: "Is this relevant?", required_answer: "yes" }] },
  });
  expect(validateSource(dormantSts).filter((i) => i.path.join(".").includes("guardrails.before_turn"))).toEqual([]);

  const stsDefaults = llmBase({
    guardrails: { before_turn: [{ question: "Is this relevant?", required_answer: "yes" }] },
  });
  stsDefaults.defaults!.model_type = "speech_to_speech";
  stsDefaults.defaults!.capabilities = {
    speech_to_speech: { provider: "openai", model: "gpt-live-1" },
    speech_to_text: { provider: "morse", model: "morse" },
  };
  expect(validateSource(stsDefaults).map((i) => i.path)).toContainEqual(
    ["participants", "intake", "guardrails", "before_turn"],
  );

  const dormantLlmOnSts = structuredClone(stsDefaults);
  intakeAgent(dormantLlmOnSts).capabilities = {
    model_inference: { provider: "fixture", model: "test" },
    text_to_speech: { provider: "morse", model: "morse" },
  };
  expect(validateSource(dormantLlmOnSts).map((i) => i.path)).toContainEqual(
    ["participants", "intake", "guardrails", "before_turn"],
  );
});

test("A19 idle mention validation follows the explicit effective type", () => {
  function idleDoc(effective: { model_type: "llm" | "speech_to_speech" }, agentPatch: Partial<AgentParticipant>) {
    const base = llmBase(agentPatch);
    Object.assign(base.defaults as object, effective);
    const intake = intakeAgent(base);
    intake.tools = { pause: { type: "platform", tool: "idle" } };
    const prompt =
      "Pause with @tool:pause today with extra words to pass the length requirement for prompts and more context here for the agent.";
    const start = new TextEncoder().encode(prompt.slice(0, prompt.indexOf("@tool:pause"))).length;
    intake.prompt = prompt;
    intake.prompt_mentions = [{
      start, end: start + "@tool:pause".length, text: "@tool:pause",
      kind: "tool", tool_ref: "pause", target: { type: "platform", tool: "idle" },
    }];
    return base;
  }
  const dormant = idleDoc({ model_type: "llm" }, { capabilities: { speech_to_speech: { provider: "test", model: "test" } } });
  expect(validateSource(dormant).filter((i) => i.path.includes("prompt_mentions"))).toEqual([]);
  const active = idleDoc({ model_type: "speech_to_speech" }, {});
  active.defaults!.capabilities = { speech_to_speech: { provider: "test", model: "test" } };
  expect(validateSource(active).map((i) => i.path)).toContainEqual(
    ["participants", "intake", "prompt_mentions", "0", "target"],
  );
});

test("A15 malformed Decisions stays fatal and is not reported as missing", () => {
  const flowDefinition = llmBase({
    guardrails: { before_turn: [{ question: "Is this relevant?", required_answer: "yes" }] },
  });
  const capabilities = flowDefinition.defaults!.capabilities!;
  (capabilities as Record<string, unknown>).decisions = "oops";
  const issues = validateSource(flowDefinition);
  expect(issues).toContainEqual(expect.objectContaining({
    code: "invalid_flow",
    path: ["defaults", "capabilities", "decisions"],
  }));
  expect(issues.filter((i) => i.code === "missing_model_selection" && JSON.stringify(i.path) === JSON.stringify(["defaults", "capabilities", "decisions"]))).toEqual([]);
});

test("A15 explicit voice is fatal on active and inactive selections including JSON", () => {
  const catalog = modelCatalogFixture;
  const active = structuredClone(editorFixture.flowDefinition);
  active.defaults!.capabilities!.text_to_speech = { provider: "elevenlabs", model: "eleven_flash_v2_5" };
  const activeIssues = voiceSelectionIssues(active, catalog);
  expect(activeIssues).toContainEqual(expect.objectContaining({
    code: "tts_voice_required",
    path: ["defaults", "capabilities", "text_to_speech", "options", "voice"],
  }));

  const inactive = structuredClone(editorFixture.flowDefinition);
  inactive.defaults = {
    model_type: "speech_to_speech",
    capabilities: { speech_to_speech: { provider: "morse", model: "morse" } },
  };
  const intake = inactive.participants.intake;
  if (intake?.type !== "agent") throw new Error("Expected an intake agent");
  intake.model_type = "speech_to_speech";
  intake.capabilities = { text_to_speech: { provider: "elevenlabs", model: "eleven_flash_v2_5" } };
  const inactiveIssues = voiceSelectionIssues(inactive, catalog);
  expect(inactiveIssues).toContainEqual(expect.objectContaining({
    code: "tts_voice_required",
    path: ["participants", "intake", "capabilities", "text_to_speech", "options", "voice"],
  }));

  const draft = parseSource(JSON.stringify(editorFixture.flowDefinition));
  const brokenFlow = structuredClone(draft.flowDefinition);
  brokenFlow.defaults!.capabilities!.text_to_speech = { provider: "elevenlabs", model: "eleven_flash_v2_5" };
  expect(() => applyJson(draft, JSON.stringify(brokenFlow), undefined, catalog)).toThrow(/options\.voice/);
  try {
    applyJson(draft, JSON.stringify(brokenFlow), undefined, catalog);
    throw new Error("Expected applyJson to throw for a missing voice");
  } catch (error) {
    expect(error).toBeInstanceOf(Error);
  }

  const brokenParticipant = structuredClone(draft.flowDefinition.participants.intake);
  if (brokenParticipant?.type !== "agent") throw new Error("Expected an intake agent");
  brokenParticipant.capabilities = { text_to_speech: { provider: "elevenlabs", model: "eleven_flash_v2_5" } };
  expect(() => applyJson(draft, JSON.stringify(brokenParticipant), "intake", catalog)).toThrow(/options\.voice/);

  const voiceDoc = parseSource(JSON.stringify(active));
  const voiceState = createEditorState({ document: voiceDoc });
  expect(editorReducer(voiceState, { type: "start", action: "save" }, catalog).pending).toBeUndefined();
});

test("gates: save allows draft missing models but blocks malformed and voice; publish blocks drafts", () => {
  const missing = structuredClone(editorFixture.flowDefinition);
  if (!missing.defaults?.capabilities) throw new Error("Expected default capabilities");
  delete missing.defaults.capabilities.text_to_speech;
  const missingDoc = parseSource(JSON.stringify(missing));
  const missingState = createEditorState({ document: missingDoc });
  expect(missingState.clientIssues.some((i) => i.code === "missing_model_selection")).toBe(true);
  expect(editorReducer(missingState, { type: "start", action: "save" }, modelCatalogFixture).pending).toBeDefined();
  expect(editorReducer(missingState, { type: "start", action: "publish" }, modelCatalogFixture).pending).toBeUndefined();

  const malformed = structuredClone(editorFixture.flowDefinition);
  const malformedIntake = malformed.participants.intake;
  if (malformedIntake?.type !== "agent") throw new Error("Expected an intake agent");
  malformedIntake.capabilities = { text_to_speech: { provider: "", model: "" } };
  const malformedState = createEditorState({ document: { ...missingDoc, flowDefinition: malformed } });
  expect(editorReducer(malformedState, { type: "start", action: "save" }, modelCatalogFixture).pending).toBeUndefined();

  const incomplete = structuredClone(missing);
  const applied = applyJson(missingDoc, JSON.stringify(incomplete));
  expect(applied.flowDefinition.defaults?.capabilities?.text_to_speech).toBeUndefined();
  const appliedState = createEditorState({ document: applied });
  expect(editorReducer(appliedState, { type: "start", action: "save" }, modelCatalogFixture).pending).toBeDefined();

  const bad = structuredClone(missing);
  const badIntake = bad.participants.intake;
  if (badIntake?.type !== "agent") throw new Error("Expected an intake agent");
  badIntake.prompt = "";
  expect(() => applyJson(missingDoc, JSON.stringify(bad))).toThrow();
});
