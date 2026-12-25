import { expect, test } from "vitest";
import { editorFixture } from "./editorFixtures";
import { applyActionResult, emptyActionFeedback, feedbackAfterEdit } from "./action-feedback";
const flowDefinition = editorFixture.flowDefinition;
const result = { status: 422, error: { code: "invalid_flow", path: ["participants", "intake", "prompt"], reason: "Prompt is required" } };

test("a validation failure persists through retries and publish success, then clears on save success", () => {
  const failed = applyActionResult(emptyActionFeedback(), flowDefinition, "save", result);
  expect(failed.backend).toEqual(result.error);
  const retry = applyActionResult(failed, flowDefinition, "save", { status: 503 });
  expect(retry.backend).toEqual(result.error);
  expect(retry.toast?.action).toBe("retry");
  const published = applyActionResult(retry, flowDefinition, "publish", { status: 200, revision: 3 });
  expect(published.backend).toEqual(result.error);
  expect(published.toast?.message).toBe("Published");
  expect(applyActionResult(published, flowDefinition, "save", { status: 201, revision: 4 }).backend).toBeUndefined();
});
test("edits retain the action outcome but clear only the edited backend field", () => {
  const failed = applyActionResult(emptyActionFeedback(), flowDefinition, "save", result);
  const next = structuredClone(flowDefinition); next.name = "Changed name";
  expect(feedbackAfterEdit(failed, flowDefinition, next).backend).toEqual(result.error);
  next.participants.intake = { type: "agent", prompt: "Changed prompt" };
  const updated = feedbackAfterEdit(failed, flowDefinition, next);
  expect(updated.backend).toBeUndefined(); expect(updated.toast).toEqual(failed.toast);
});
test("a late backend error is not attached to a field already changed since submission", () => {
  const current = structuredClone(flowDefinition); current.participants.intake = { type: "agent", prompt: "Already fixed" };
  const state = applyActionResult(emptyActionFeedback(), current, "save", result, flowDefinition);
  expect(state.backend).toBeUndefined(); expect(state.toast?.tone).toBe("error");
});
test("client-blocked actions replace the toast without introducing a backend issue", () => {
  const state = applyActionResult(emptyActionFeedback(), flowDefinition, "save", { clientIssues: [result.error] });
  expect(state.toast?.message).toBe("Fix 1 issue before saving"); expect(state.backend).toBeUndefined();
});
test("missing flows, forbidden authoring and expired sessions retain explicit authoring gates", () => {
  const missing = applyActionResult(emptyActionFeedback(), flowDefinition, "save", { status: 404, error: { code: "flow_not_found" } });
  expect(missing.saveDisabled).toBe(true); expect(missing.authoringDisabled).toBe(false);
  const forbidden = applyActionResult(missing, flowDefinition, "publish", { status: 403, error: { code: "authoring_forbidden" } });
  expect(forbidden.authoringDisabled).toBe(true);
  const expired = applyActionResult(forbidden, flowDefinition, "save", { status: 401 });
  expect(expired.sessionExpired).toBe(true); expect(expired.saveDisabled).toBe(true);
});

test("a stale draft clears once client validation no longer reports its consumer", () => {
  const ttsPath = ["defaults", "capabilities", "text_to_speech"];
  const draft = { code: "missing_model_selection", path: ttsPath, reason: "intake requires text_to_speech for agent replies." };
  const failed = applyActionResult(emptyActionFeedback(), flowDefinition, "save", { status: 201, revision: 2,
    validationErrors: [draft] }, flowDefinition, []);
  expect(failed.backendIssues).toBeUndefined();
  const listed = applyActionResult(emptyActionFeedback(), flowDefinition, "save", { status: 201, revision: 2,
    validationErrors: [draft] }, flowDefinition, [draft]);
  expect(listed.backendIssues).toHaveLength(1);
  const cleared = feedbackAfterEdit(listed, flowDefinition, flowDefinition, []);
  expect(cleared.backendIssues).toBeUndefined();
  const kept = feedbackAfterEdit(listed, flowDefinition, flowDefinition, [draft]);
  expect(kept.backendIssues).toHaveLength(1);
  const otherConsumer = feedbackAfterEdit(listed, flowDefinition, flowDefinition,
    [{ code: "missing_model_selection", path: ttsPath, reason: "bbb requires text_to_speech for agent replies." }]);
  expect(otherConsumer.backendIssues).toBeUndefined();
});

test("a rejected publish keeps the aggregate in the toast but not in field fallback", () => {
  const ttsPath = ["defaults", "capabilities", "text_to_speech"];
  const draft = { code: "missing_model_selection", path: ttsPath, reason: "intake requires text_to_speech for agent replies." };
  const doc = structuredClone(flowDefinition);
  doc.defaults!.capabilities = {};
  const rejected = applyActionResult(emptyActionFeedback(), doc, "publish",
    { status: 409, error: { ...draft, code: "flow_not_publishable", validationErrors: [draft] } }, doc, [draft]);
  expect(rejected.toast?.tone).toBe("error");
  expect(rejected.backend).toBeUndefined();
  expect(rejected.backendIssues).toEqual([draft]);
  const next = structuredClone(doc);
  next.defaults!.model_type = "speech_to_speech";
  const afterEdit = feedbackAfterEdit(rejected, doc, next, []);
  expect(afterEdit.backendIssues).toBeUndefined();
  expect(afterEdit.backend).toBeUndefined();
  expect(afterEdit.toast).toEqual(rejected.toast);
});

test("independent backend errors survive edits that leave their field value unchanged", () => {
  const failed = applyActionResult(emptyActionFeedback(), flowDefinition, "save",
    { status: 422, error: { code: "provider_credential_unavailable", path: ["defaults", "capabilities", "model_inference"], reason: "No usable google credential" } });
  const next = structuredClone(flowDefinition); next.name = "Renamed";
  expect(feedbackAfterEdit(failed, flowDefinition, next).backend).toEqual(failed.backend);
});
