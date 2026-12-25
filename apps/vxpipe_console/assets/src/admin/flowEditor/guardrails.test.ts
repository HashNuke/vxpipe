import { expect, test } from "vitest";
import { parseSource, serializeSource } from "./source";
import { validateSource } from "./validation";
import { renameParticipant } from "./participants";
import { formatThreshold, moveGuardrailQuestion, parseThreshold, passPreview, setGuardrailQuestions } from "./guardrails";

function baseSource(version = "20261128.01") {
  return {
    schema_version: version,
    incoming_call: { caller: "caller", handled_by: "intake" },
    defaults: {
      model_type: "llm",
      capabilities: {
        model_inference: { provider: "fixture", model: "test" },
        text_to_speech: { provider: "morse", model: "morse" },
        speech_to_text: { provider: "morse", model: "morse" },
        decisions: { provider: "openai", model: "gpt-6-luna" },
      },
    },
    participants: {
      caller: { type: "human", connection: { service: "web", mode: "receive", admission: "start_call" } },
      intake: {
        type: "agent",
        prompt: "Help the caller with their own account. Ask clarifying questions about their request, confirm the details, and transfer only when asked.",
        transfers: ["scheduling"],
        guardrails: {
          before_turn: [{ question: "Is the caller asking about their own account?", required_answer: "yes" }],
          after_turn: [{ question: "Does this response disclose another patient's details?", required_answer: "no", probability_threshold: 0.75, response: "I can only discuss your own account." }],
          before_outgoing_transfer: [{ question: "Is the requested destination unrelated to the caller's issue?", required_answer: "no" }],
        },
      },
      scheduling: { type: "human", connection: { service: "web", mode: "receive", admission: "transfer" } },
    },
  };
}

test("20261128.01 guardrails round-trip without generated ids", () => {
  const document = parseSource(JSON.stringify(baseSource()));
  expect(document.readOnly).toBe(false);
  expect(validateSource(document.flowDefinition)).toEqual([]);
});

test("new questions carry no id until the backend assigns one", async () => {
  const document = parseSource(JSON.stringify(baseSource()));
  const next = setGuardrailQuestions(document, "intake", "before_turn", [
    { question: "Is the caller asking about their own account?", required_answer: "yes" },
  ]);
  const saved = next.flowDefinition.participants.intake as unknown as Record<string, unknown>;
  expect(saved).toHaveProperty("guardrails");
  const event = (saved.guardrails as Record<string, unknown[]>).before_turn[0] as Record<string, unknown>;
  expect(event).not.toHaveProperty("id");
});

test("client validation requires an explicit required answer", async () => {
  const document = parseSource(JSON.stringify(baseSource()));
  const next = setGuardrailQuestions(document, "intake", "before_turn", [{ question: "Is this blocked?" } as never]);
  expect(validateSource(next.flowDefinition)).toEqual(
    expect.arrayContaining([expect.objectContaining({ path: ["participants", "intake", "guardrails", "before_turn", "0", "required_answer"] })]),
  );
});

test("threshold helpers use the P(Yes) scale with a 0.70 default", () => {
  expect(formatThreshold(undefined)).toBe("");
  expect(formatThreshold(0.7)).toBe("0.70");
  expect(parseThreshold("")).toBeUndefined();
  expect(parseThreshold("0.75")).toBe(0.75);
  expect(parseThreshold("0.7")).toBe(0.7);
  expect(parseThreshold("1.00")).toBe(1);
  expect(parseThreshold("0.777")).toBeNull();
  expect(parseThreshold("yes")).toBeNull();
  expect(passPreview(undefined, "yes")).toBe("Passes when P(Yes) ≥ 0.70");
  expect(passPreview(0.75, "no")).toBe("Passes when P(Yes) < 0.75");
  expect(passPreview(0, "yes")).toBe("Always passes: P(Yes) ≥ 0.00 always holds, so Yes is always inferred.");
  expect(passPreview(0, "no")).toBe("Always fails: P(Yes) ≥ 0.00 always holds, so Yes is always inferred.");
  expect(passPreview(0, undefined)).toBe("Choose Yes or No to preview when this passes.");
  expect(passPreview(undefined, undefined)).toBe("Choose Yes or No to preview when this passes.");
  expect(passPreview(0.75, undefined)).toBe("Choose Yes or No to preview when this passes.");
  expect(passPreview(1, undefined)).toBe("Choose Yes or No to preview when this passes.");
  expect(passPreview(1, "yes")).toBe("Passes only when P(Yes) = 1.00.");
});

test("reorder keeps backend-assigned ids stable", async () => {
  const document = parseSource(JSON.stringify(baseSource()));
  const questions = moveGuardrailQuestion([
    { id: "first_question", question: "First?", required_answer: "yes" },
    { id: "second_question", question: "Second?", required_answer: "no" },
  ], 0, 1);
  const moved = setGuardrailQuestions(document, "intake", "before_turn", questions);
  expect(questions.map((entry) => entry.id)).toEqual(["second_question", "first_question"]);
  expect(validateSource(moved.flowDefinition)).toEqual([]);
});

test("participant rename preserves guardrail questions", () => {
  const document = parseSource(JSON.stringify(baseSource()));
  const renamed = renameParticipant(document, "intake", "reception");
  const guardrails = (renamed.flowDefinition.participants.reception as unknown as { guardrails: object }).guardrails;
  expect(guardrails).toMatchObject({ before_turn: [{ required_answer: "yes" }], after_turn: [{ required_answer: "no" }] });
  expect(renamed.flowDefinition.participants.intake).toBeUndefined();
  expect(validateSource(renamed.flowDefinition)).toEqual([]);
});

test("guardrails survive JSON serialization without generated ids", () => {
  const document = parseSource(JSON.stringify(baseSource()));
  const roundTripped = parseSource(serializeSource(document));
  expect(roundTripped.flowDefinition).toEqual(document.flowDefinition);
});

test("the editor accepts only the current flow schema", () => {
  const current = parseSource(JSON.stringify(baseSource("20261128.01")));
  expect(current.readOnly).toBe(false);
  for (const version of ["20260915.01", "20261004.01", "20261125.01", "20990101.01"]) {
    expect(() => parseSource(JSON.stringify(baseSource(version)))).toThrow(/schema version/i);
  }
});

test("empty question lists need no Decisions model", () => {
  const flowDefinition = baseSource();
  delete (flowDefinition.participants.intake as Record<string, unknown>).guardrails;
  delete (flowDefinition.defaults.capabilities as Record<string, unknown>).decisions;
  const document = parseSource(JSON.stringify(flowDefinition));
  expect(validateSource(document.flowDefinition)).toEqual([]);
});

test("questions without a Decisions model are flagged on the call settings", () => {
  const flowDefinition = baseSource();
  delete (flowDefinition.defaults.capabilities as Record<string, unknown>).decisions;
  const document = parseSource(JSON.stringify(flowDefinition));
  expect(validateSource(document.flowDefinition)).toEqual(
    expect.arrayContaining([expect.objectContaining({ code: "missing_model_selection", path: ["defaults", "capabilities", "decisions"] })]),
  );
});

test("per-agent Decisions overrides are rejected", () => {
  const flowDefinition = baseSource();
  (flowDefinition.participants.intake as Record<string, unknown>).capabilities = { decisions: { provider: "openai", model: "gpt-6-luna" } };
  const document = parseSource(JSON.stringify(flowDefinition));
  expect(validateSource(document.flowDefinition)).toEqual(
    expect.arrayContaining([expect.objectContaining({ path: ["participants", "intake", "capabilities", "decisions"] })]),
  );
});

test("turn checks are rejected for speech-to-speech agents", () => {
  const flowDefinition = baseSource();
  (flowDefinition.participants.intake as Record<string, unknown>).model_type = "speech_to_speech";
  (flowDefinition.participants.intake as Record<string, unknown>).capabilities = { speech_to_speech: { provider: "openai", model: "gpt-live-1" } };
  const document = parseSource(JSON.stringify(flowDefinition));
  const issues = validateSource(document.flowDefinition);
  expect(issues).toEqual(expect.arrayContaining([
    expect.objectContaining({ path: ["participants", "intake", "guardrails", "before_turn"] }),
    expect.objectContaining({ path: ["participants", "intake", "guardrails", "after_turn"] }),
  ]));
  expect(issues.some((issue) => issue.path.join(".") === "participants.intake.guardrails.before_outgoing_transfer")).toBe(false);
});

test("a dormant speech selection under an LLM agent does not reject turn checks", () => {
  const flowDefinition = baseSource();
  (flowDefinition.participants.intake as Record<string, unknown>).capabilities = { speech_to_speech: { provider: "openai", model: "gpt-live-1" } };
  const document = parseSource(JSON.stringify(flowDefinition));
  expect(validateSource(document.flowDefinition).filter((issue) => issue.path.join(".").includes("guardrails.before_turn"))).toEqual([]);
  expect(validateSource(document.flowDefinition).filter((issue) => issue.path.join(".").includes("guardrails.after_turn"))).toEqual([]);
});

test("malformed thresholds, ids and responses are rejected with field paths", () => {
  const flowDefinition = baseSource("20261128.01");
  const guardrails = (flowDefinition.participants.intake as unknown as { guardrails: { before_turn: Record<string, unknown>[] } }).guardrails;
  guardrails.before_turn = [
    { id: "Bad Id", question: "", required_answer: "maybe", probability_threshold: "high", response: 42 },
    { id: "ok_id", question: "Fine?", required_answer: "yes", probability_threshold: 0.777 },
  ];
  const document = parseSource(JSON.stringify(flowDefinition));
  const paths = validateSource(document.flowDefinition).map((issue) => issue.path.join("."));
  expect(paths).toEqual(expect.arrayContaining([
    "participants.intake.guardrails.before_turn.0.id",
    "participants.intake.guardrails.before_turn.0.question",
    "participants.intake.guardrails.before_turn.0.required_answer",
    "participants.intake.guardrails.before_turn.0.probability_threshold",
    "participants.intake.guardrails.before_turn.0.response",
    "participants.intake.guardrails.before_turn.1.probability_threshold",
  ]));
});

test("question lists are bounded", () => {
  const flowDefinition = baseSource();
  const guardrails = (flowDefinition.participants.intake as unknown as { guardrails: { before_turn: Record<string, unknown>[] } }).guardrails;
  guardrails.before_turn = Array.from({ length: 33 }, (_, index) => ({ question: `Question ${index}?`, required_answer: "yes" }));
  const document = parseSource(JSON.stringify(flowDefinition));
  expect(validateSource(document.flowDefinition)).toEqual(
    expect.arrayContaining([expect.objectContaining({ path: ["participants", "intake", "guardrails", "before_turn"] })]),
  );
});

test("a retained revision source is rejected on schema_version", () => {
  const flowDefinition = baseSource("20261125.01");
  delete (flowDefinition.participants.intake as Record<string, unknown>).guardrails;
  delete (flowDefinition.defaults as Record<string, unknown>).capabilities;
  expect(() => parseSource(JSON.stringify(flowDefinition))).toThrow(/schema version/i);
});
