import { expect, test } from "vitest";
import { editorFixture } from "./editorFixtures";
import { validateSource } from "./validation";
import { backendIssue, backendIssues, issueCounts, mergeBackendIssues, mergeIssues, retainBackendIssue } from "./issues";
import type { SourceIssue } from "./types";
const flowDefinition = editorFixture.flowDefinition;
const prompt: SourceIssue = { code: "invalid_flow", path: ["participants", "intake", "prompt"], reason: "Prompt is required" };

test("counts place entry, settings and participant issues on their node and tab", () => {
  const issues = [prompt, { ...prompt, path: ["participants", "caller", "connection", "service"] }, { ...prompt, path: ["defaults", "capabilities", "text_to_speech"] }, { ...prompt, path: ["future_field"] }];
  expect(issueCounts(flowDefinition, issues)).toEqual({ nodes: { intake: 1, $entry: 1, $settings: 2 }, tabs: { intake: { prompt: 1 }, $settings: { connection: 1, defaults: 1 } } });
});
test("an entry error fixed in whole-call JSON also marks the Entry node", () => {
  const issue = { ...prompt, path: ["participants", "caller", "description"] };
  expect(issueCounts(flowDefinition, [issue]).nodes.$entry).toBe(1);
});

test("a repeated backend issue appears once, while distinct reasons remain", () => {
  expect(mergeIssues([prompt], { reason: prompt.reason, path: prompt.path, code: prompt.code })).toEqual([prompt]);
  expect(mergeIssues([prompt], { ...prompt, reason: "Policy rejected this prompt" })).length(2);
});
test("backend field errors survive unrelated edits and clear when their value changes", () => {
  const next = structuredClone(flowDefinition); next.name = "Renamed";
  expect(retainBackendIssue(prompt, flowDefinition, next)).toEqual(prompt);
  next.participants.intake = { type: "agent", prompt: "Help the caller" };
  expect(retainBackendIssue(prompt, flowDefinition, next)).toBeUndefined();
});
test("editing inside an errored collection clears it, and unknown paths persist", () => {
  const next = structuredClone(flowDefinition); delete next.participants.intake;
  expect(retainBackendIssue({ ...prompt, path: ["participants"] }, flowDefinition, next)).toBeUndefined();
  const unknown = { ...prompt, path: ["future_field"] };
  expect(retainBackendIssue(unknown, flowDefinition, next)).toEqual(unknown);
});
test("field error state excludes network, permission, conflict and malformed-request outcomes", () => {
  for (const code of ["authoring_forbidden", "revision_conflict", "flow_not_found", "invalid_request", "flow_authoring_unavailable"]) {
    expect(backendIssue(flowDefinition, { status: 403, error: { ...prompt, code } })).toBeUndefined();
  }
  expect(backendIssue(flowDefinition, { status: 422, error: prompt })).toEqual(prompt);
  expect(backendIssue(flowDefinition, { status: 401, error: prompt })).toBeUndefined();
});
test("private-material errors never display the backend reason or source value", () => {
  const issue = backendIssue(flowDefinition, { status: 422, error: { code: "private_flow_material", path: prompt.path, reason: "secret-value" } });
  expect(issue?.reason).toBe("Remove credentials or secrets from Agent intake › Prompt");
  expect(JSON.stringify(issue)).not.toContain("secret-value");
});

test("a rejected publish exposes every recognized draft issue with its field path", () => {
  const missing: SourceIssue = { code: "missing_model_selection", path: ["defaults", "capabilities", "text_to_speech"], reason: "agent requires text_to_speech for agent replies." };
  const entry: SourceIssue = { code: "missing_model_selection", path: ["participants", "__entry__", "opening"], reason: "__entry__ needs an opening voice." };
  const result = { status: 409, error: { code: "flow_not_publishable", path: missing.path, reason: missing.reason, validationErrors: [missing, entry] } };
  expect(backendIssues(flowDefinition, result)).toEqual([missing, entry]);
  expect(mergeBackendIssues([prompt], [missing, entry])).toEqual([prompt, missing, entry]);
  expect(mergeBackendIssues([missing], [missing, entry])).toEqual([missing, entry]);
});

test("merging keeps every backend consumer on a shared path without duplicating a client finding", () => {
  const ttsPath = ["defaults", "capabilities", "text_to_speech"];
  const first: SourceIssue = { code: "missing_model_selection", path: ttsPath, reason: "intake requires text_to_speech for agent replies." };
  const second: SourceIssue = { code: "missing_model_selection", path: ttsPath, reason: "specialist briefing requires text_to_speech." };
  const client: SourceIssue = { code: "missing_model_selection", path: ttsPath, reason: "intake requires text_to_speech for agent replies." };
  expect(mergeBackendIssues([client], [first, second])).toEqual([first, second]);
  expect(mergeBackendIssues([], [first, second])).toEqual([first, second]);
});

test("merging keeps distinct client consumers alongside retained backend consumers", () => {
  const ttsPath = ["defaults", "capabilities", "text_to_speech"];
  const backend: SourceIssue = { code: "missing_model_selection", path: ttsPath, reason: "bbb requires text_to_speech for agent replies." };
  const clientB: SourceIssue = { code: "missing_model_selection", path: ttsPath, reason: "bbb requires text_to_speech for agent replies." };
  const clientC: SourceIssue = { code: "missing_model_selection", path: ttsPath, reason: "ccc requires text_to_speech for agent replies." };
  expect(mergeBackendIssues([clientB, clientC], [backend])).toEqual([clientC, backend]);
});

test("partial correction retains only still-applicable consumers", () => {
  const ttsPath = ["defaults", "capabilities", "text_to_speech"];
  const before = structuredClone(flowDefinition);
  const next = structuredClone(flowDefinition);
  const retained = (reason: string) => ({ code: "missing_model_selection", path: ttsPath, reason });
  const backendA = retained("aaa requires text_to_speech for agent replies.");
  const backendB = retained("bbb requires text_to_speech for agent replies.");
  // Overlapping: bbb still missing, aaa fixed.
  const clientOverlapping = [retained("bbb requires text_to_speech for agent replies."), retained("ccc requires text_to_speech for agent replies.")];
  expect(retainBackendIssue(backendA, before, next, clientOverlapping)).toBeUndefined();
  expect(retainBackendIssue(backendB, before, next, clientOverlapping)).toEqual(backendB);
  expect(mergeBackendIssues(clientOverlapping, [backendB]).map((i) => i.reason).sort()).toEqual(clientOverlapping.map((i) => i.reason).sort());
  // Nonoverlapping: guardrail consumer at a different path is independent.
  const decisionsPath = ["defaults", "capabilities", "decisions"];
  const guardrail: SourceIssue = { code: "missing_model_selection", path: decisionsPath, reason: "intake requires decisions for guardrails." };
  expect(retainBackendIssue(guardrail, before, next, clientOverlapping)).toBeUndefined();
  expect(retainBackendIssue(guardrail, before, next, [guardrail])).toEqual(guardrail);
});

test("draft retention follows client applicability while single-field failures keep value retention", () => {
  const ttsPath = ["defaults", "capabilities", "text_to_speech"];
  const draft: SourceIssue = { code: "missing_model_selection", path: ttsPath, reason: "intake requires text_to_speech for agent replies." };
  const service: SourceIssue = { code: "provider_credential_unavailable", path: ["defaults", "capabilities", "model_inference"], reason: "No usable google credential" };
  const matchingClient: SourceIssue = { code: "missing_model_selection", path: ttsPath, reason: "intake requires text_to_speech for agent replies." };
  const otherConsumer: SourceIssue = { code: "missing_model_selection", path: ttsPath, reason: "bbb requires text_to_speech for agent replies." };
  expect(retainBackendIssue(draft, flowDefinition, flowDefinition, [matchingClient])).toEqual(draft);
  expect(retainBackendIssue(draft, flowDefinition, flowDefinition, [otherConsumer])).toBeUndefined();
  expect(retainBackendIssue(draft, flowDefinition, flowDefinition, [])).toBeUndefined();
  const next = structuredClone(flowDefinition); next.name = "Renamed";
  expect(retainBackendIssue(service, flowDefinition, next)).toEqual(service);
  next.participants.intake = { type: "agent", prompt: "Help the caller" };
  expect(retainBackendIssue(service, flowDefinition, next)).toEqual(service);
});

test("an Entry opening draft deduplicates on code, path and reason", () => {
  const doc = structuredClone(flowDefinition);
  (doc.participants as Record<string, unknown>).__entry__ = { type: "entry", opening: { type: "text", text: "Welcome." } };
  if (doc.defaults?.capabilities) delete doc.defaults.capabilities.text_to_speech;
  const client = validateSource(doc).filter((issue) => JSON.stringify(issue.path) === JSON.stringify(["participants", "__entry__", "opening"]));
  expect(client).toHaveLength(1);
  const persisted: SourceIssue = { code: "missing_model_selection", path: ["participants", "__entry__", "opening"], reason: client[0]!.reason };
  expect(mergeBackendIssues(client, [persisted])).toEqual([persisted]);
  expect(mergeIssues(client, persisted)).toEqual([persisted]);
  expect(retainBackendIssue(persisted, doc, doc, client)).toEqual(persisted);
  expect(issueCounts(doc, mergeBackendIssues(client, [persisted]))).toEqual(issueCounts(doc, [persisted]));
});
