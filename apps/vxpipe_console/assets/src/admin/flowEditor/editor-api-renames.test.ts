import { expect, test, vi } from "vitest";
import type { EditorFetch } from "./editor-api";
import { createEditorApi } from "./editor-api";
import { editorFixture } from "./editorFixtures";

const reply = (value: unknown, status = 200) => Promise.resolve(new Response(JSON.stringify(value), { status }));
const stored = { flow_id: "hello", revision: 2, latest_revision: 3, published_revision: 1, flow_definition: editorFixture.flowDefinition };

test("a save with renames sends the rename map alongside the source", async () => {
  const fetch = vi.fn<EditorFetch>(() => reply({ flow: stored }, 201));
  const api = createEditorApi("tenant", "csrf", fetch);
  const renames = Object.create(null) as Record<string, string>;
  Object.defineProperty(renames, "intake", { value: "greeter", writable: true, enumerable: true, configurable: true });
  await api.execute({ id: 1, action: "save", flowId: "hello", flowDefinition: editorFixture.flowDefinition, participantRenames: renames }, new AbortController().signal);
  const [, init] = fetch.mock.calls[0];
  expect(JSON.parse(String(init?.body))).toEqual({ prompt_mentions_version: 1, flow_definition: editorFixture.flowDefinition, participant_renames: { intake: "greeter" } });
});

test("a save without renames sends the source and writer capability", async () => {
  const fetch = vi.fn<EditorFetch>(() => reply({ flow: stored }, 201));
  const api = createEditorApi("tenant", "csrf", fetch);
  await api.execute({ id: 1, action: "save", flowDefinition: editorFixture.flowDefinition }, new AbortController().signal);
  const [, init] = fetch.mock.calls[0];
  expect(JSON.parse(String(init?.body))).toEqual({ prompt_mentions_version: 1, flow_definition: editorFixture.flowDefinition });
});
