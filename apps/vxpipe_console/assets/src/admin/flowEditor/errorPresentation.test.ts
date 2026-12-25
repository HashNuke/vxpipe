import { expect, test } from "vitest";
import fixture from "../../../../../../examples/contracts/flow-editor-validation.json";
import { locateIssue, actionOutcome } from "./errorPresentation";
import type { FlowDefinition } from "./types";
const flowDefinition = fixture.bases.incoming as FlowDefinition;

const locations = [
  [["incoming_call", "phone_handler", "fallback"], "$settings", "connection", "Call settings › If unanswered"],
  [["participants", "assistant", "model_type"], "assistant", "voice", "Agent assistant › Model type"],
  [["participants", "assistant", "prompt"], "assistant", "prompt", "Agent assistant › Prompt"],
  [["participants", "assistant", "first_message", "text"], "assistant", "prompt", "Agent assistant › First message"],
  [["participants", "assistant", "capabilities", "text_to_speech", "model"], "assistant", "voice", "Agent assistant › Text to speech"],
  [["participants", "assistant", "variable_permissions", "contact"], "assistant", "variables", "Agent assistant › Section permissions"],
  [["participants", "assistant", "transfers", "0"], "assistant", "transfers", "Agent assistant › Transfer destinations"],
  [["participants", "assistant", "tools", "lookup", "integration"], "assistant", "tools", "Agent assistant › Tools"],
  [["participants", "support", "connection", "number"], "support", "connection", "Human agent support › Connection"],
  [["participants", "caller", "connection", "number"], "$settings", "connection", "Call settings › Connection"],
  [["incoming_call", "handled_by"], "$settings", "connection", "Call settings › Handled by"],
  [["defaults", "capabilities", "model_inference", "provider"], "$settings", "defaults", "Call settings › Model inference"],
  [["call_variables", "sections", "contact", "schema", "properties", "phone", "type"], "$settings", "variables", "Call settings › Variables"],
  [["wait_sounds", "call_setup"], "$settings", "media", "Call settings › Wait sounds"],
  [["media_policy", "record_audio"], "$settings", "media", "Call settings › Media"],
  [["participants", "__entry__", "opening", "text"], "$settings", "connection", "Call settings › Entry"],
  [["participants", "__entry__", "capabilities", "text_to_speech"], "$settings", "connection", "Call settings › Entry"],
  [["participants", "caller", "capabilities", "speech_to_text"], "$source", "json", "Flow JSON › Caller"],
  [["participants", "caller", "while_present", "record_audio"], "$source", "json", "Flow JSON › Caller"],
  [["participants", "caller", "description"], "$source", "json", "Flow JSON › Caller"],
  [["participants", "caller", "transfer_notice"], "$source", "json", "Flow JSON › Caller"],
  [["tool_visibility_overrides", "assistant", "lookup"], "$settings", "advanced", "Call settings › Tool visibility"],
] as const;
for (const [path, nodeId, tab, label] of locations) test(`issue placement: ${path.join(".")}`, () => {
  expect(locateIssue(flowDefinition, [...path])).toMatchObject({ nodeId, tab, label, field: [...path] });
});

test("unknown fields and missing participants keep the backend reason and go to the issues list", () => {
  for (const path of [["new_field"], ["participants", "missing", "prompt"], ["participants", "assistant", "new_field"]]) {
    expect(locateIssue(flowDefinition, path)).toBeNull();
    expect(actionOutcome(flowDefinition, "save", { status: 422, error: { code: "invalid_flow", path, reason: "New server rule." } })).toMatchObject({ message: "Couldn't save: New server rule.", action: "show", location: null, issue: { path } });
  }
});

test("description issues stay in the issues list instead of targeting removed form fields", () => {
  for (const key of ["assistant", "support"]) {
    expect(locateIssue(flowDefinition, ["participants", key, "description"])).toBeNull();
  }
});

test("success and local rejection outcomes carry revision and first issue", () => {
  expect(actionOutcome(flowDefinition, "save", { status: 201, revision: 3 })).toMatchObject({ tone: "success", message: "Draft saved", persistent: false });
  expect(actionOutcome(flowDefinition, "publish", { status: 200, revision: 3 })).toMatchObject({ tone: "success", message: "Published" });
  const issue = { code: "invalid_flow", path: ["participants", "assistant", "prompt"], reason: "is required" };
  expect(actionOutcome(flowDefinition, "save", { clientIssues: [issue, issue] })).toMatchObject({ message: "Fix 2 issues before saving", action: "show", location: { nodeId: "assistant" } });
  expect(actionOutcome(flowDefinition, "publish", { status: 409, error: { ...issue, code: "flow_not_publishable" } })).toMatchObject({ message: "Couldn't publish: Agent assistant › Prompt is required", action: "show", persistent: true });
});

const failures = [
  [422, "provider_credential_unavailable", "No usable selected provider credential for this tenant", "services"],
  [403, "provider_service_forbidden", "This tenant can't use selected provider", "services"],
  [422, "telephony_caller_id_missing", "Selected phone service has no outbound caller ID number", "services"],
  [422, "invalid_telephony_route", "The phone number isn't routable through the selected phone service", "show"],
  [422, "private_flow_material", "Remove credentials or secrets from Agent assistant › Prompt", "show"],
  [409, "revision_conflict", "This flow changed while saving. Reload to see the latest revision", "reload"],
  [404, "flow_not_found", "This flow no longer exists", undefined],
  [403, "authoring_forbidden", "You don't have permission to change flows", undefined],
  [401, "invalid_api_key", "Your session expired. Changes in this tab are kept until you leave the page", undefined],
  [400, "invalid_request", "Couldn't save: the editor sent an invalid request", undefined],
  [503, "flow_authoring_unavailable", "Couldn't save. Try again", "retry"],
  [0, "network_error", "Couldn't save. Try again", "retry"],
] as const;
for (const [status, code, message, action] of failures) test(`action outcome: ${code}`, () => {
  expect(actionOutcome(flowDefinition, "save", { status, error: { code, path: ["participants", "assistant", "prompt"], reason: "server fallback" } })).toMatchObject({ tone: "error", persistent: true, message, action });
});

test("provider failures identify the selection without leaking option values", () => {
  const selected = structuredClone(flowDefinition);
  selected.defaults = { model_type: "llm", capabilities: { model_inference: { provider: "fixture", model: "test" }, text_to_speech: { provider: "deepgram", model: "flux", options: { voice: "hannah", api_key: "never-show-this" } }, speech_to_text: { provider: "morse", model: "morse" } } };
  const result = actionOutcome(selected, "save", { status: 422, error: { code: "provider_credential_unavailable", path: ["defaults", "capabilities", "text_to_speech"] } });
  expect(result.message).toBe("No usable deepgram credential for this tenant");
  expect(result.location?.tab).toBe("defaults");
  expect(JSON.stringify(result)).not.toContain("never-show-this");
});

test("an occupied number blocks publishing with a useful message while drafts remain editable", () => {
  expect(actionOutcome(flowDefinition, "publish", { status: 409, error: { code: "phone_number_in_use" } })).toMatchObject({
    tone: "error", message: "This phone number is already assigned to another published flow. Choose a different number.",
  });
});

test("default display names avoid a duplicated role prefix", () => {
  const named = structuredClone(flowDefinition);
  named.participants["assistant"] = { ...(named.participants["assistant"] as Record<string, unknown>), name: "Agent" } as never;
  expect(locateIssue(named, ["participants", "assistant", "prompt"])?.label).toBe("Agent › Prompt");
  const second = structuredClone(flowDefinition);
  second.participants["assistant"] = { ...(second.participants["assistant"] as Record<string, unknown>), name: "Agent 2" } as never;
  expect(locateIssue(second, ["participants", "assistant", "prompt"])?.label).toBe("Agent 2 › Prompt");
});
