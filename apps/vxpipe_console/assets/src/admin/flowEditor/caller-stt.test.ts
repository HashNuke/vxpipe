import { expect, test } from "vitest";
import { validateSource } from "./validation";
import { locateIssue } from "./errorPresentation";
import { parseSource, serializeSource } from "./source";
import type { FlowDefinition } from "./types";

const prompt =
  "Help the caller schedule an appointment. Ask which date and time they prefer, confirm the details, and transfer to the specialist when needed.";

function base(): FlowDefinition {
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
      intake: { type: "agent", prompt },
    },
  };
}

test("an LLM agent without call STT is a draft issue at the call STT path with guide", () => {
  const flowDefinition = base();
  delete flowDefinition.defaults!.capabilities!.speech_to_text;
  const issues = validateSource(flowDefinition).filter((i) => i.code === "missing_model_selection");
  expect(issues).toContainEqual(
    expect.objectContaining({
      code: "missing_model_selection",
      path: ["defaults", "capabilities", "speech_to_text"],
    }),
  );
  const stt = issues.find((i) => JSON.stringify(i.path) === JSON.stringify(["defaults", "capabilities", "speech_to_text"]))!;
  expect(stt.reason).toBe("This flow requires caller speech recognition. Choose a model in Call settings → Models → Speech-to-Text.");
  expect(locateIssue(flowDefinition, stt.path)).toMatchObject({ nodeId: "$settings", tab: "defaults" });
});

test("provider-controlled STS without call STT is valid", () => {
  const flowDefinition = base();
  flowDefinition.defaults!.model_type = "speech_to_speech";
  flowDefinition.defaults!.capabilities = { speech_to_speech: { provider: "morse", model: "morse" } };
  const issues = validateSource(flowDefinition).filter((i) => i.code === "missing_model_selection");
  expect(issues).toEqual([]);
});

test("externally controlled STS without call STT is a draft issue", () => {
  const flowDefinition = base();
  flowDefinition.defaults!.model_type = "speech_to_speech";
  flowDefinition.defaults!.capabilities = {
    speech_to_speech: { provider: "morse", model: "morse", options: { turn_control: "external" } },
  };
  const issues = validateSource(flowDefinition).filter((i) => i.code === "missing_model_selection");
  expect(issues).toContainEqual(
    expect.objectContaining({ path: ["defaults", "capabilities", "speech_to_text"] }),
  );
});

test("hybrid turn control without call STT is a draft issue", () => {
  const flowDefinition = base();
  flowDefinition.defaults!.model_type = "speech_to_speech";
  flowDefinition.defaults!.capabilities = {
    speech_to_speech: { provider: "morse", model: "morse", options: { turn_control: "hybrid" } },
  };
  const issues = validateSource(flowDefinition).filter((i) => i.code === "missing_model_selection");
  expect(issues).toContainEqual(
    expect.objectContaining({ path: ["defaults", "capabilities", "speech_to_text"] }),
  );
});

test("a staff STT override survives reload and works with no call STT", () => {
  const flowDefinition = base();
  flowDefinition.defaults!.model_type = "speech_to_speech";
  flowDefinition.defaults!.capabilities = {
    speech_to_speech: { provider: "morse", model: "morse" },
    text_to_speech: { provider: "morse", model: "morse" },
  };
  flowDefinition.participants.specialist = {
    type: "human",
    connection: { service: "web", mode: "receive", admission: "transfer" },
    capabilities: { speech_to_text: { provider: "deepgram", model: "flux-general-en" } },
  };
  const reloaded = parseSource(serializeSource({ readOnly: false, flowDefinition })).flowDefinition;
  expect(reloaded.participants.specialist).toMatchObject({
    capabilities: { speech_to_text: { provider: "deepgram", model: "flux-general-en" } },
  });
  // No requiring agent, so no call STT draft issue even though the call has none.
  expect(validateSource(reloaded).filter((i) => i.code === "missing_model_selection")).toEqual([]);
});

test("saving transcripts off does not hide a missing recognition issue", () => {
  const flowDefinition = base();
  delete flowDefinition.defaults!.capabilities!.speech_to_text;
  flowDefinition.media_policy = { save_transcripts: false };
  const issues = validateSource(flowDefinition).filter((i) => i.code === "missing_model_selection");
  expect(issues).toContainEqual(
    expect.objectContaining({ path: ["defaults", "capabilities", "speech_to_text"] }),
  );
});
