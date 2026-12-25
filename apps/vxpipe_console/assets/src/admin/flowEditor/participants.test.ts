import { applyJson } from "./json-edits";
import { agent } from "./edits";
import { expect, test } from "vitest";
import { parseSource } from "./source";
import { addParticipant, addParticipantWithDefaults, removeParticipant, renameParticipant, setParticipantName, setTransfer } from "./participants";
import { editedKeys, participantRenames, snapshotKeys } from "./participant-renames";

function document() {
  return parseSource(JSON.stringify({schema_version: "20261128.01",
    defaults: { model_type: "llm", capabilities: {
      model_inference: { provider: "fixture", model: "test" },
      text_to_speech: { provider: "morse", model: "morse" },
      speech_to_text: { provider: "morse", model: "morse" },
    } },
    incoming_call: {caller: "caller", handled_by: "assistant"}, participants: {
    caller: {type: "human", connection: {service: "web", mode: "receive", admission: "start_call"}},
    assistant: {type: "agent", prompt: "Keep assistant in this literal prompt.", transfers: ["human"], while_present: {audio_routes: {assistant: ["caller"]}}},
    human: {type: "human", connection: {service: "web", mode: "receive", admission: "transfer"}},
    observer: {type: "agent", prompt: "Observe.", transfers: ["assistant"]},
  }, media_policy: {audio_routes: {caller: ["assistant"], assistant: ["human"]}, transcript_routes: {assistant: ["observer"]}}, tool_visibility_overrides: {assistant: {transfer: "full"}}}));
}

test("renaming rewrites every participant reference and preserves literal text", () => {
  const original = document();
  const renamed = renameParticipant(original, "assistant", "reception");
  expect(renamed.flowDefinition.incoming_call?.handled_by).toBe("reception");
  expect(renamed.flowDefinition.participants.assistant).toBeUndefined();
  expect(renamed.flowDefinition.participants.reception).toMatchObject({prompt: "Keep assistant in this literal prompt.", while_present: {audio_routes: {reception: ["caller"]}}});
  expect(renamed.flowDefinition.participants.observer).toMatchObject({transfers: ["reception"]});
  expect(renamed.flowDefinition.media_policy).toEqual({audio_routes: {caller: ["reception"], reception: ["human"]}, transcript_routes: {reception: ["observer"]}});
  expect(renamed.flowDefinition.tool_visibility_overrides).toEqual({reception: {transfer: "full"}});
  expect(original).toEqual(document());
  expect(renameParticipant(original, "caller", "customer").flowDefinition.incoming_call?.caller).toBe("customer");
});

test("renaming a transfer target rewrites the caller keypad on Entry", () => {
  const flowDefinition = document().flowDefinition;
  const original = parseSource(JSON.stringify({ ...flowDefinition, schema_version: "20261128.01", participants: {
    ...flowDefinition.participants,
    __entry__: { type: "entry", keypad_actions: { caller: { "1": { type: "transfer", participant: "assistant" } } } },
  } }));
  expect(renameParticipant(original, "assistant", "reception").flowDefinition.participants.__entry__).toMatchObject({
    keypad_actions: { caller: { "1": { type: "transfer", participant: "reception" } } },
  });
});

test("participant names are validated and cannot overwrite another participant", () => {
  for (const key of ["", "bad name", "human"]) expect(() => renameParticipant(document(), "assistant", key)).toThrow();
  expect(() => renameParticipant(document(), "missing", "new")).toThrow();
  const renamed = renameParticipant(document(), "assistant", "__proto__");
  expect(Object.hasOwn(renamed.flowDefinition.participants, "__proto__")).toBe(true);
  expect(renamed.flowDefinition.incoming_call?.handled_by).toBe("__proto__");
});

test("removing a destination cleans transfers and routes; removing the handler leaves a required choice", () => {
  const removed = removeParticipant(document(), "assistant");
  expect(removed.flowDefinition.incoming_call?.handled_by).toBe("");
  expect(removed.flowDefinition.participants.observer).toMatchObject({transfers: []});
  expect(removed.flowDefinition.media_policy?.audio_routes).toEqual({caller: []});
  expect(removed.flowDefinition.tool_visibility_overrides).toEqual({});
  expect(() => removeParticipant(document(), "caller")).toThrow("caller or callee");
});

test("adding participants and changing transfers keeps a single edge and generated visibility valid", () => {
  let edited = addParticipant(document(), "specialist", "agent");
  edited = setTransfer(edited, "assistant", "specialist", true);
  edited = setTransfer(edited, "assistant", "specialist", true);
  expect(edited.flowDefinition.participants.assistant).toMatchObject({transfers: ["human", "specialist"]});
  edited = setTransfer(edited, "assistant", "human", false);
  edited = setTransfer(edited, "assistant", "specialist", false);
  expect(edited.flowDefinition.tool_visibility_overrides?.assistant).toEqual({});
  expect(() => setTransfer(edited, "human", "specialist", true)).toThrow();
  expect(() => setTransfer(edited, "assistant", "assistant", true)).toThrow();
  expect(addParticipant(document(), "support", "human").flowDefinition.participants.support).toMatchObject({type: "human", connection: {service: "web", mode: "receive", admission: "transfer"}});
});

test("historical schemas are rejected on schema_version", () => {
  const raw = JSON.stringify({ ...document().flowDefinition, schema_version: "20260915.01" });
  expect(() => parseSource(raw)).toThrow(/schema version/i);
});

test("new human transfers require transfer admission, while stale references can still be removed", () => {
  const flowDefinition = document();
  flowDefinition.flowDefinition.participants.human = {type: "human", connection: {service: "web", mode: "receive", admission: "start_call"}};
  expect(() => setTransfer(flowDefinition, "assistant", "human", true)).toThrow("transfer");
  expect(setTransfer(flowDefinition, "assistant", "human", false).flowDefinition.participants.assistant).toMatchObject({transfers: []});
});

test("new agents start with Hangup without changing existing participants", () => {
  const initial = document();
  const next = addParticipant(initial, "new_agent", "agent");
  expect(next.flowDefinition.participants.new_agent).toMatchObject({ tools: { hangup: { type: "platform", tool: "hangup" } } });
  expect(next.flowDefinition.participants.assistant).toEqual(initial.flowDefinition.participants.assistant);
  expect(addParticipant(initial, "guest", "human").flowDefinition.participants.guest).not.toHaveProperty("tools");
});

test("numbered adds assign collision-safe refs, unique default names and a retained sequence", () => {
  const initial = document();
  const first = addParticipantWithDefaults(initial, "agent");
  expect(first.key).toBe("p1");
  expect(first.document.flowDefinition.participants.p1).toMatchObject({ type: "agent", name: "Agent" });
  expect(first.document.flowDefinition.participant_key_sequence).toBe(1);
  const second = addParticipantWithDefaults(first.document, "human");
  expect(second.key).toBe("p2");
  expect(second.document.flowDefinition.participants.p2).toMatchObject({ type: "human", name: "Human" });
  expect(second.document.flowDefinition.participant_key_sequence).toBe(2);
});

test("add, delete and re-add never reuses a retired numbered ref", () => {
  const first = addParticipantWithDefaults(document(), "agent");
  const removed = removeParticipant(first.document, first.key);
  const readded = addParticipantWithDefaults(removed, "agent");
  expect(readded.key).not.toBe(first.key);
  expect(readded.document.flowDefinition.participants[first.key]).toBeUndefined();
  expect(readded.document.flowDefinition.participant_key_sequence).toBe(2);
});

test("a name edit changes only the name and preserves every reference", () => {
  const renamed = setParticipantName(document(), "assistant", "  Billing desk  ");
  expect(renamed.flowDefinition.participants.assistant).toMatchObject({ name: "Billing desk", transfers: ["human"] });
  expect(renamed.flowDefinition.incoming_call?.handled_by).toBe("assistant");
  expect(renamed.flowDefinition.participants.observer).toMatchObject({ transfers: ["assistant"] });
  expect(renamed.flowDefinition.media_policy?.audio_routes).toEqual({ caller: ["assistant"], assistant: ["human"] });
});

test("clearing a name falls back to the ref without touching references", () => {
  const named = setParticipantName(document(), "assistant", "Billing desk");
  const cleared = setParticipantName(named, "assistant", "   ");
  expect(cleared.flowDefinition.participants.assistant).not.toHaveProperty("name");
  expect(cleared.flowDefinition.incoming_call?.handled_by).toBe("assistant");
});

test("a name edit preserves recovery and keyed policies with no rename map", () => {
  const initial = parseSource(JSON.stringify({
    schema_version: "20261128.01",
    defaults: { model_type: "llm", capabilities: {
      model_inference: { provider: "fixture", model: "test" },
      text_to_speech: { provider: "morse", model: "morse" },
      speech_to_text: { provider: "morse", model: "morse" },
    } },
    incoming_call: { caller: "caller", handled_by: "assistant" },
    transfer_policy: { attempt_timeout_ms: 10000, recovery_destination: "assistant" },
    participants: {
      caller: { type: "human", connection: { service: "web", mode: "receive", admission: "start_call" } },
      assistant: { type: "agent", prompt: "Help.", transfers: ["human"], while_present: { audio_routes: { assistant: ["caller"] }, transcript_routes: { caller: ["assistant"] } } },
      human: { type: "human", connection: { service: "web", mode: "receive", admission: "transfer" } },
    },
    media_policy: { audio_routes: { caller: ["assistant"], assistant: ["human"] }, transcript_routes: { assistant: ["caller"] } },
    tool_visibility_overrides: { assistant: { transfer: "full" } },
  }));
  const renamed = setParticipantName(initial, "assistant", "Billing desk");
  const expected = structuredClone(initial.flowDefinition);
  if (expected.participants.assistant?.type === "agent") expected.participants.assistant.name = "Billing desk";
  expect(renamed.flowDefinition).toEqual(expected);
  expect(renamed.flowDefinition.transfer_policy).toEqual({ attempt_timeout_ms: 10000, recovery_destination: "assistant" });
  expect(renamed.flowDefinition.media_policy).toEqual(initial.flowDefinition.media_policy);
  expect(renamed.flowDefinition.tool_visibility_overrides).toEqual({ assistant: { transfer: "full" } });
  expect(renamed.flowDefinition.participants.assistant).toMatchObject({ transfers: ["human"] });
  const keys = editedKeys(snapshotKeys(initial.flowDefinition), renamed.flowDefinition);
  expect(participantRenames(keys)).toBeUndefined();
});

test("an explicit imported ref outside the generator range leaves the counter alone", () => {
  const saved = addParticipant(document(), "p9007199254740992", "agent");
  expect(saved.flowDefinition.participant_key_sequence).toBeUndefined();
  expect(addParticipantWithDefaults(saved, "agent").key).toBe("p1");
});

test("renaming participant keys preserves relative pressers and rewrites transfer destinations", () => {
  const initial = document();
  initial.flowDefinition.participants.human!.keypad_actions = { self: { "9": { type: "transfer", participant: "assistant" } }, caller: { "9": { type: "transfer", participant: "caller" } } };
  initial.flowDefinition.participants.observer!.keypad_actions = { caller: { "3": { type: "variable", section: "human", path: ["human"] } } };
  const staff = renameParticipant(initial, "human", "staff");
  const reception = renameParticipant(staff, "assistant", "reception");
  const customer = renameParticipant(reception, "caller", "customer");
  const { participants } = customer.flowDefinition;
  expect(participants.staff?.keypad_actions).toEqual({ self: { "9": { type: "transfer", participant: "reception" } }, caller: { "9": { type: "transfer", participant: "customer" } } });
  expect(participants.observer?.keypad_actions).toEqual({ caller: { "3": { type: "variable", section: "human", path: ["human"] } } });
  expect(renameParticipant(customer, "staff", "caller").flowDefinition.participants.caller?.keypad_actions).toEqual(participants.staff?.keypad_actions);
});

function protectedRoutes() {
  const doc = addParticipant(document(), "billing", "agent");
  for (const key of ["assistant", "observer"]) {
    const owner = agent(doc.flowDefinition, key);
    owner.prompt = "Help the caller with billing and transfer them to a specialist when they need assistance with their account."
    owner.transfers = ["billing", "human"];
    owner.tools = { data_request: { type: "platform", tool: "data_request", settings: {
      url: "https://example.com/check", success_field: { section: "crm", variable: key },
      timeout_seconds: 120, retry_limit: 1, protected_transfers: ["billing", "human"],
    } } };
  }
  return doc;
}

test("removing a route clears only that agent's matching data request requirement", () => {
  const doc = protectedRoutes();
  const next = setTransfer(doc, "assistant", "billing", false);
  expect(agent(next.flowDefinition, "assistant").tools?.data_request?.settings?.protected_transfers).toEqual(["human"]);
  expect(next.flowDefinition.participants.observer).toEqual(doc.flowDefinition.participants.observer);
  const none = setTransfer(next, "assistant", "human", false);
  expect(agent(none.flowDefinition, "assistant").tools?.data_request?.settings?.protected_transfers).toEqual([]);
  const restored = setTransfer(none, "assistant", "billing", true);
  expect(agent(restored.flowDefinition, "assistant").tools?.data_request?.settings?.protected_transfers).toEqual([]);
});

test("data request requirements follow destination key renames and participant deletion", () => {
  const renamed = renameParticipant(protectedRoutes(), "billing", "accounts");
  const removed = removeParticipant(renamed, "accounts");
  for (const key of ["assistant", "observer"]) {
    expect(agent(renamed.flowDefinition, key).tools?.data_request?.settings?.protected_transfers).toEqual(["accounts", "human"]);
    expect(agent(removed.flowDefinition, key).tools?.data_request?.settings?.protected_transfers).toEqual(["human"]);
  }
});

test("removing a destination in participant JSON clears its saved requirement", () => {
  const doc = protectedRoutes();
  const participant = { ...agent(doc.flowDefinition, "assistant"), transfers: ["human"] };
  const next = applyJson(doc, JSON.stringify(participant), "assistant");
  expect(agent(next.flowDefinition, "assistant").tools?.data_request?.settings?.protected_transfers).toEqual(["human"]);
});
