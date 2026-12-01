import { expect, test } from "vitest";
import { editedKeys, participantRenames, snapshotKeys } from "./participant-renames";
import { editorFixture } from "./editorFixtures";

test("a participant named __proto__ is an ordinary source or destination in a rename", () => {
  const participant = editorFixture.source.participants.intake!;
  const source = {...editorFixture.source, participants: {["__proto__"]: participant}};
  const renamed = {...source, participants: {host: participant}};
  const keys = editedKeys(snapshotKeys(source), renamed, {previous: "__proto__", next: "host"});
  expect(participantRenames(keys)).toEqual({["__proto__"]: "host"});
  expect(participantRenames(editedKeys(keys, source, {previous: "host", next: "__proto__"}))).toBeUndefined();
});
