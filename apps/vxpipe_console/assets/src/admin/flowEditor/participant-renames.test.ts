import { expect, test } from "vitest";
import { editedKeys, participantRenames, snapshotKeys } from "./participant-renames";
import { editorFixture } from "./editorFixtures";

test("a participant named __proto__ is an ordinary source or destination in a rename", () => {
  const participant = editorFixture.flowDefinition.participants.intake!;
  const flowDefinition = {...editorFixture.flowDefinition, participants: {["__proto__"]: participant}};
  const renamed = {...flowDefinition, participants: {host: participant}};
  const keys = editedKeys(snapshotKeys(flowDefinition), renamed, {previous: "__proto__", next: "host"});
  expect(participantRenames(keys)).toEqual({["__proto__"]: "host"});
  expect(participantRenames(editedKeys(keys, flowDefinition, {previous: "host", next: "__proto__"}))).toBeUndefined();
});
