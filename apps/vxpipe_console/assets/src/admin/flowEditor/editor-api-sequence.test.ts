import { expect, test, vi } from "vitest";
import { editorFixture } from "./editorFixtures";
import { createEditorApi } from "./editor-api";

const reply = (value: unknown, status = 200) => Promise.resolve(new Response(JSON.stringify(value), { status }));
const stored = { flow_id: "hello", revision: 2, latest_revision: 3, published_revision: 1, flow_definition: editorFixture.flowDefinition };

test("save includes base_revision for managed flows and omits it for new flows", async () => {
  const fetch = vi.fn<typeof globalThis.fetch>(() => reply({ flow: stored }, 201));
  const api = createEditorApi("tenant", "csrf", fetch);
  const signal = new AbortController().signal;

  await api.execute({ id: 1, action: "save", flowId: "hello", revision: 2, flowDefinition: editorFixture.flowDefinition }, signal);
  const updateBody = JSON.parse(fetch.mock.calls.at(-1)?.[1]?.body as string);
  expect(updateBody.base_revision).toBe(2);
  expect(updateBody.prompt_mentions_version).toBe(1);
  expect(updateBody.flow_definition).toEqual(editorFixture.flowDefinition);

  await api.execute({ id: 2, action: "save", flowDefinition: editorFixture.flowDefinition }, signal);
  const createBody = JSON.parse(fetch.mock.calls.at(-1)?.[1]?.body as string);
  expect(createBody.base_revision).toBeUndefined();
  expect(createBody.prompt_mentions_version).toBe(1);
});

test("validation accepts a covering watermark and rejects decreases", async () => {
  const { validateSource } = await import("./validation");
  const base = { ...editorFixture.flowDefinition, participant_key_sequence: 4, participants: { ...editorFixture.flowDefinition.participants, p4: editorFixture.flowDefinition.participants.intake! } };
  expect(validateSource(base)).toEqual([]);
  const bad = { ...editorFixture.flowDefinition, participant_key_sequence: -1 };
  expect(validateSource(bad).some((issue) => issue.path.join(".") === "participant_key_sequence")).toBe(true);
});
