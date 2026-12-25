import { expect, test } from "vitest";
import { validateSource } from "./validation";
import { locateIssue } from "./errorPresentation";
import {
  fieldKeyForVoicePath,
  openedVoiceSelection,
  parseInlineVoiceSummaries,
  participantVoiceFieldKey,
} from "./voice-summaries";
import type { FlowDefinition } from "./types";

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
      intake: {
        type: "agent",
        prompt:
          "Help the caller schedule an appointment. Ask which date and time they prefer, confirm the details, and transfer to the specialist when needed.",
      },
    },
  };
}

function withEntry(flowDefinition: FlowDefinition, entry: Record<string, unknown>): FlowDefinition {
  const next = structuredClone(flowDefinition);
  (next.participants as Record<string, unknown>).__entry__ = { type: "entry", ...entry };
  return next;
}

test("Entry text opening validates without an STS veto", () => {
  const flowDefinition = withEntry(base(), { opening: { type: "text", text: "Welcome." } });
  flowDefinition.defaults!.model_type = "speech_to_speech";
  flowDefinition.defaults!.capabilities = {
    speech_to_speech: { provider: "morse", model: "morse" },
    text_to_speech: { provider: "morse", model: "morse" },
    speech_to_text: { provider: "morse", model: "morse" },
  };
  const issues = validateSource(flowDefinition);
  expect(issues.filter((i) => i.code === "opening_model_conflict")).toEqual([]);
  expect(issues).toEqual([]);
});

test("Entry text opening without an effective voice is a draft at the Entry opening", () => {
  const flowDefinition = withEntry(base(), { opening: { type: "text", text: "Welcome." } });
  delete flowDefinition.defaults!.capabilities!.text_to_speech;
  const issues = validateSource(flowDefinition);
  expect(issues).toContainEqual(
    expect.objectContaining({ code: "missing_model_selection", path: ["participants", "__entry__", "opening"] }),
  );
  const issue = issues.find(
    (i) => i.code === "missing_model_selection" && JSON.stringify(i.path) === JSON.stringify(["participants", "__entry__", "opening"]),
  )!;
  expect(issue.reason).toBe("Choose an Entry voice or set Call settings → Models → Text-to-Speech for the spoken opening.");
  expect(locateIssue(flowDefinition, ["participants", "__entry__", "opening"])).toMatchObject({
    nodeId: "$settings",
    tab: "connection",
  });
});

test("Entry file opening and no opening need no call TTS", () => {
  const file = withEntry(base(), { opening: { type: "file_url", url: "https://example.test/welcome.wav" } });
  delete file.defaults!.capabilities!.text_to_speech;
  file.participants.intake = {
    type: "agent",
    prompt:
      "Help the caller schedule an appointment. Ask which date and time they prefer, confirm the details, and transfer to the specialist when needed.",
    capabilities: { text_to_speech: { provider: "morse", model: "morse" } },
  };
  expect(validateSource(file).filter((i) => JSON.stringify(i.path) === JSON.stringify(["participants", "__entry__", "opening"]))).toEqual([]);

  const none = withEntry(base(), {});
  delete none.defaults!.capabilities!.text_to_speech;
  none.participants.intake = file.participants.intake;
  expect(validateSource(none).filter((i) => JSON.stringify(i.path) === JSON.stringify(["participants", "__entry__", "opening"]))).toEqual([]);
});

test("Entry allows only a text_to_speech capability and no inline opening voice", () => {
  const ok = withEntry(base(), {
    opening: { type: "text", text: "Hi." },
    capabilities: { text_to_speech: { provider: "morse", model: "morse" } },
  });
  expect(validateSource(ok).filter((i) => i.path[1] === "__entry__" && i.path[2] === "capabilities")).toEqual([]);

  const badKind = withEntry(base(), {
    opening: { type: "text", text: "Hi." },
    capabilities: { speech_to_text: { provider: "morse", model: "morse" } },
  });
  expect(validateSource(badKind)).toContainEqual(
    expect.objectContaining({ path: ["participants", "__entry__", "capabilities", "speech_to_text"] }),
  );

  const inline = withEntry(base(), {
    opening: { type: "text", text: "Hi.", text_to_speech: { provider: "morse", model: "morse" } },
  });
  expect(validateSource(inline)).toContainEqual(
    expect.objectContaining({ path: ["participants", "__entry__", "opening", "text_to_speech"] }),
  );
});

test("top-level opening_audio is rejected and Entry opening shapes are enforced", () => {
  const legacy = { ...base(), opening_audio: { type: "text", text: "Hi." } } as unknown as FlowDefinition;
  expect(validateSource(legacy)).toContainEqual(expect.objectContaining({ path: ["opening_audio"] }));

  const missingText = withEntry(base(), { opening: { type: "text", text: "" } });
  expect(validateSource(missingText)).toContainEqual(
    expect.objectContaining({ path: ["participants", "__entry__", "opening", "text"] }),
  );

  const badUrl = withEntry(base(), { opening: { type: "file_url", url: "http://example.test/welcome.wav" } });
  expect(validateSource(badUrl)).toContainEqual(
    expect.objectContaining({ path: ["participants", "__entry__", "opening", "url"] }),
  );
});

test("Entry voice uses the ordinary participant summary key", () => {
  expect(participantVoiceFieldKey("__entry__", "text_to_speech")).toBe('["__entry__","text_to_speech"]');
  expect(fieldKeyForVoicePath(["participants", "__entry__", "opening", "text"], "text_to_speech")).toBe(
    '["__entry__","text_to_speech"]',
  );
  expect(fieldKeyForVoicePath(["participants", "__entry__", "capabilities", "text_to_speech"], "text_to_speech")).toBe(
    '["__entry__","text_to_speech"]',
  );
  expect(fieldKeyForVoicePath(["opening_audio", "type"], "text_to_speech")).toBeUndefined();

  const flowDefinition = withEntry(base(), {
    opening: { type: "text", text: "Hi." },
    capabilities: { text_to_speech: { provider: "morse", model: "morse" } },
  });
  expect(
    openedVoiceSelection(flowDefinition, ["participants", "__entry__", "opening"], "text_to_speech"),
  ).toEqual({ provider: "morse", model: "morse" });

  const summaries = parseInlineVoiceSummaries({
    defaults: {},
    participants: { __entry__: { text_to_speech: { id: "v", name: "V", attributes: [], provider: "morse", credential_name: "default" } } },
  });
  expect(summaries?.['["__entry__","text_to_speech"]']).toBeDefined();
});
