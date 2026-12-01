import { expect, test } from "vitest";
import { addParticipant, removeParticipant, renameParticipant } from "./participants";
import { createEditorState, editorReducer, isDirty, type EditorState } from "./editor-state";
import { editorFixture } from "./editorFixtures";
import { fieldKeyForVoicePath } from "./voice-summaries";

const base = structuredClone(editorFixture);
if (base.source.participants.intake?.type === "agent") {
  base.source.defaults = { capabilities: { text_to_speech: { provider: "elevenlabs", model: "eleven_flash_v2_5", credential_name: "office", options: { voice: "river" } } } };
}
const saved = (): EditorState => createEditorState({ document: base, saved: { callSpecId: "spec-1", revision: 3, publishedRevision: null } });

function rename(state: EditorState, previous: string, next: string): EditorState {
  return editorReducer(state, { type: "edit", document: renameParticipant(state.document, previous, next), rename: { previous, next } });
}

test("a participant rename is snapshotted with the save", () => {
  const renamed = rename(saved(), "intake", "greeter");
  const started = editorReducer(renamed, { type: "start", action: "save" });
  expect(started.pending).toMatchObject({ action: "save", participantRenames: { intake: "greeter" } });
});

test("a save without renames sends no rename map", () => {
  const edited = editorReducer(saved(), { type: "edit", document: { ...base, source: { ...base.source, name: "New" } } });
  const started = editorReducer(edited, { type: "start", action: "save" });
  expect(started.pending).not.toHaveProperty("participantRenames");
});

test("a bulk JSON edit with the same keys sends no rename map", () => {
  const renamed = editorReducer(saved(), { type: "edit", document: renameParticipant(base, "intake", "greeter") });
  const started = editorReducer(renamed, { type: "start", action: "save" });
  expect(started.pending).not.toHaveProperty("participantRenames");
});

test("a delete and recreate without a rename event sends no rename map", () => {
  let state = editorReducer(saved(), { type: "edit", document: removeParticipant(base, "intake") });
  state = editorReducer(state, {
    type: "edit",
    document: renameParticipant(removeParticipant(base, "specialist"), "intake", "intake"),
  });
  const started = editorReducer(state, { type: "start", action: "save" });
  expect(started.pending).not.toHaveProperty("participantRenames");
});

test("deleting and re-adding then renaming tracks nothing", () => {
  let state = saved();
  state = editorReducer(state, { type: "edit", document: removeParticipant(state.document, "specialist") });
  state = editorReducer(state, { type: "edit", document: addParticipant(state.document, "specialist", "human") });
  state = editorReducer(state, { type: "edit", document: renameParticipant(state.document, "specialist", "greeter"), rename: { previous: "specialist", next: "greeter" } });
  const started = editorReducer(state, { type: "start", action: "save" });
  expect(started.pending).not.toHaveProperty("participantRenames");
});

test("renaming then deleting and reusing the name tracks nothing", () => {
  let state = saved();
  state = editorReducer(state, { type: "edit", document: renameParticipant(state.document, "specialist", "front"), rename: { previous: "specialist", next: "front" } });
  state = editorReducer(state, { type: "edit", document: removeParticipant(state.document, "front") });
  state = editorReducer(state, { type: "edit", document: addParticipant(state.document, "front", "human") });
  const started = editorReducer(state, { type: "start", action: "save" });
  expect(started.pending).not.toHaveProperty("participantRenames");
});

test("a __proto__ rename is tracked as an ordinary key", () => {
  const state = rename(saved(), "intake", "__proto__");
  const started = editorReducer(state, { type: "start", action: "save" });
  expect(Object.prototype.hasOwnProperty.call(started.pending!.participantRenames!, "__proto__")).toBe(false);
  expect(Object.prototype.hasOwnProperty.call(started.pending!.participantRenames!, "intake")).toBe(true);
  expect(started.pending!.participantRenames!.intake).toBe("__proto__");
});

test("a swap within one save stays correct", () => {
  let state = rename(saved(), "intake", "tmp");
  state = rename(state, "specialist", "intake");
  state = rename(state, "tmp", "specialist");
  expect(editorReducer(state, { type: "start", action: "save" }).pending).toMatchObject({
    participantRenames: { intake: "specialist", specialist: "intake" },
  });
});

test("edits made during a save are rebased onto the new revision", async () => {
  let state = rename(saved(), "intake", "greeter");
  state = editorReducer(state, { type: "start", action: "save" });
  const sent = state.pending!.source;
  const inflight = rename(state, "greeter", "host");
  const completed = editorReducer(inflight, { type: "complete", id: 1, result: { status: 201, revision: 4 } });
  expect(completed.saved?.revision).toBe(4);
  const next = editorReducer(completed, { type: "start", action: "save" });
  expect(next.pending).toMatchObject({ participantRenames: { greeter: "host" } });
  expect(next.pending!.source).not.toBe(sent);
});

test("a completed save with no inflight edits clears the rename map", () => {
  const renamed = rename(saved(), "intake", "greeter");
  const started = editorReducer(renamed, { type: "start", action: "save" });
  const completed = editorReducer(started, { type: "complete", id: 1, result: { status: 201, revision: 4 } });
  expect(editorReducer(completed, { type: "start", action: "save" }).pending).not.toHaveProperty("participantRenames");
  expect(fieldKeyForVoicePath(["participants", "greeter"], "text_to_speech", completed.openedKeys))
    .toBe(JSON.stringify(["intake", "text_to_speech"]));
});

test("the first save keeps a rename made while its snapshot was in flight", () => {
  const started = editorReducer(createEditorState({document: base}), {type: "start", action: "save"});
  const edited = rename(started, "intake", "host");
  const completed = editorReducer(edited, {type: "complete", id: 1, result: {status: 201, revision: 1, callSpecId: "new"}});
  expect(editorReducer(completed, {type: "start", action: "save"}).pending?.participantRenames).toEqual({intake: "host"});
});

test("swapping identical participants still requires saving the rename map", () => {
  const document = addParticipant(addParticipant(base, "1", "agent"), "2", "agent");
  let state = createEditorState({document, saved: {callSpecId: "spec", revision: 1, publishedRevision: null}});
  state = rename(rename(rename(state, "1", "tmp"), "2", "1"), "tmp", "2");
  expect(state.document.source).toEqual(document.source);
  expect(isDirty(state)).toBe(true);
});

test("a delete and reuse during a save does not move the old summary onto the new key", () => {
  let state = rename(saved(), "specialist", "front");
  state = editorReducer(state, { type: "start", action: "save" });
  const sent = state.pending!.source;
  let inflight = editorReducer(state, { type: "edit", document: removeParticipant(state.document, "front") });
  inflight = editorReducer(inflight, { type: "edit", document: addParticipant(inflight.document, "front", "human") });
  inflight = editorReducer(inflight, { type: "edit", document: renameParticipant(inflight.document, "front", "host"), rename: { previous: "front", next: "host" } });
  const completed = editorReducer(inflight, { type: "complete", id: 1, result: { status: 201, revision: 4 } });
  expect(completed.saved?.revision).toBe(4);
  expect(completed.document.source).toEqual(inflight.document.source);
  const next = editorReducer(completed, { type: "start", action: "save" });
  expect(next.pending).not.toHaveProperty("participantRenames");
  expect(next.pending!.source).not.toBe(sent);
  expect(Object.keys(next.pending!.source.participants)).toContain("host");
});
