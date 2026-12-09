import { expect, test, vi } from "vitest";
import type { EditorFetch } from "./editor-api";
import { createEditorApi } from "./editor-api";
import { editorFixture } from "./editorFixtures";

const reply = (value: unknown, status = 200) => Promise.resolve(new Response(JSON.stringify(value), { status }));
const stored = { flow_id: "hello", revision: 2, latest_revision: 3, published_revision: 1, source: editorFixture.source };

test("a save with renames sends the rename map alongside the source", async () => {
  const fetch = vi.fn((_input: RequestInfo | URL) => reply({ flow: stored }, 201));
  const api = createEditorApi("tenant", "csrf", fetch as EditorFetch);
  const renames = Object.create(null) as Record<string, string>;
  Object.defineProperty(renames, "intake", { value: "greeter", writable: true, enumerable: true, configurable: true });
  await api.execute({ id: 1, action: "save", flowId: "hello", source: editorFixture.source, participantRenames: renames }, new AbortController().signal);
  const [, init] = fetch.mock.calls[0] as unknown as [string, RequestInit];
  expect(JSON.parse(String(init.body))).toEqual({ prompt_mentions_version: 1, source: editorFixture.source, participant_renames: { intake: "greeter" } });
});

test("a save without renames sends the source and writer capability", async () => {
  const fetch = vi.fn((_input: RequestInfo | URL) => reply({ flow: stored }, 201));
  const api = createEditorApi("tenant", "csrf", fetch as EditorFetch);
  await api.execute({ id: 1, action: "save", source: editorFixture.source }, new AbortController().signal);
  const [, init] = fetch.mock.calls[0] as unknown as [string, RequestInit];
  expect(JSON.parse(String(init.body))).toEqual({ prompt_mentions_version: 1, source: editorFixture.source });
});
