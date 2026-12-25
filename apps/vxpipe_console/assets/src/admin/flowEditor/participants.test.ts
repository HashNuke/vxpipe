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
  expect(renamed.source.incoming_call?.handled_by).toBe("reception");
  expect(renamed.source.participants.assistant).toBeUndefined();
  expect(renamed.source.participants.reception).toMatchObject({prompt: "Keep assistant in this literal prompt.", while_present: {audio_routes: {reception: ["caller"]}}});
  expect(renamed.source.participants.observer).toMatchObject({transfers: ["reception"]});
  expect(renamed.source.media_policy).toEqual({audio_routes: {caller: ["reception"], reception: ["human"]}, transcript_routes: {reception: ["observer"]}});
  expect(renamed.source.tool_visibility_overrides).toEqual({reception: {transfer: "full"}});
  expect(original).toEqual(document());
  expect(renameParticipant(original, "caller", "customer").source.incoming_call?.caller).toBe("customer");
});

test("renaming a transfer target rewrites the caller keypad on Entry", () => {
  const source = document().source;
  const original = parseSource(JSON.stringify({ ...source, schema_version: "20261128.01", participants: {
    ...source.participants,
    __entry__: { type: "entry", keypad_actions: { caller: { "1": { type: "transfer", participant: "assistant" } } } },
  } }));
  expect(renameParticipant(original, "assistant", "reception").source.participants.__entry__).toMatchObject({
    keypad_actions: { caller: { "1": { type: "transfer", participant: "reception" } } },
  });
});

test("participant names are validated and cannot overwrite another participant", () => {
  for (const key of ["", "bad name", "human"]) expect(() => renameParticipant(document(), "assistant", key)).toThrow();
  expect(() => renameParticipant(document(), "missing", "new")).toThrow();
  const renamed = renameParticipant(document(), "assistant", "__proto__");
  expect(Object.hasOwn(renamed.source.participants, "__proto__")).toBe(true);
  expect(renamed.source.incoming_call?.handled_by).toBe("__proto__");
});

test("removing a destination cleans transfers and routes; removing the handler leaves a required choice", () => {
  const removed = removeParticipant(document(), "assistant");
  expect(removed.source.incoming_call?.handled_by).toBe("");
  expect(removed.source.participants.observer).toMatchObject({transfers: []});
  expect(removed.source.media_policy?.audio_routes).toEqual({caller: []});
  expect(removed.source.tool_visibility_overrides).toEqual({});
  expect(() => removeParticipant(document(), "caller")).toThrow("caller or callee");
});

test("adding participants and changing transfers keeps a single edge and generated visibility valid", () => {
  let edited = addParticipant(document(), "specialist", "agent");
  edited = setTransfer(edited, "assistant", "specialist", true);
  edited = setTransfer(edited, "assistant", "specialist", true);
  expect(edited.source.participants.assistant).toMatchObject({transfers: ["human", "specialist"]});
  edited = setTransfer(edited, "assistant", "human", false);
  edited = setTransfer(edited, "assistant", "specialist", false);
  expect(edited.source.tool_visibility_overrides?.assistant).toEqual({});
  expect(() => setTransfer(edited, "human", "specialist", true)).toThrow();
  expect(() => setTransfer(edited, "assistant", "assistant", true)).toThrow();
  expect(addParticipant(document(), "support", "human").source.participants.support).toMatchObject({type: "human", connection: {service: "web", mode: "receive", admission: "transfer"}});
});

test("historical schemas are rejected on schema_version", () => {
  const raw = JSON.stringify({ ...document().source, schema_version: "20260915.01" });
  expect(() => parseSource(raw)).toThrow(/schema version/i);
});

test("new human transfers require transfer admission, while stale references can still be removed", () => {
  const source = document();
  source.source.participants.human = {type: "human", connection: {service: "web", mode: "receive", admission: "start_call"}};
  expect(() => setTransfer(source, "assistant", "human", true)).toThrow("transfer");
  expect(setTransfer(source, "assistant", "human", false).source.participants.assistant).toMatchObject({transfers: []});
});

test("new agents start with Hangup without changing existing participants", () => {
  const initial = document();
  const next = addParticipant(initial, "new_agent", "agent");
  expect(next.source.participants.new_agent).toMatchObject({ tools: { hangup: { type: "platform", tool: "hangup" } } });
  expect(next.source.participants.assistant).toEqual(initial.source.participants.assistant);
  expect(addParticipant(initial, "guest", "human").source.participants.guest).not.toHaveProperty("tools");
});

test("numbered adds assign collision-safe refs, unique default names and a retained sequence", () => {
  const initial = document();
  const first = addParticipantWithDefaults(initial, "agent");
  expect(first.key).toBe("p1");
  expect(first.document.source.participants.p1).toMatchObject({ type: "agent", name: "Agent" });
  expect(first.document.source.participant_key_sequence).toBe(1);
  const second = addParticipantWithDefaults(first.document, "human");
  expect(second.key).toBe("p2");
  expect(second.document.source.participants.p2).toMatchObject({ type: "human", name: "Human" });
  expect(second.document.source.participant_key_sequence).toBe(2);
});

test("add, delete and re-add never reuses a retired numbered ref", () => {
  const first = addParticipantWithDefaults(document(), "agent");
  const removed = removeParticipant(first.document, first.key);
  const readded = addParticipantWithDefaults(removed, "agent");
  expect(readded.key).not.toBe(first.key);
  expect(readded.document.source.participants[first.key]).toBeUndefined();
  expect(readded.document.source.participant_key_sequence).toBe(2);
});

test("a name edit changes only the name and preserves every reference", () => {
  const renamed = setParticipantName(document(), "assistant", "  Billing desk  ");
  expect(renamed.source.participants.assistant).toMatchObject({ name: "Billing desk", transfers: ["human"] });
  expect(renamed.source.incoming_call?.handled_by).toBe("assistant");
  expect(renamed.source.participants.observer).toMatchObject({ transfers: ["assistant"] });
  expect(renamed.source.media_policy?.audio_routes).toEqual({ caller: ["assistant"], assistant: ["human"] });
});

test("clearing a name falls back to the ref without touching references", () => {
  const named = setParticipantName(document(), "assistant", "Billing desk");
  const cleared = setParticipantName(named, "assistant", "   ");
  expect(cleared.source.participants.assistant).not.toHaveProperty("name");
  expect(cleared.source.incoming_call?.handled_by).toBe("assistant");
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
  const expected = structuredClone(initial.source);
  if (expected.participants.assistant?.type === "agent") expected.participants.assistant.name = "Billing desk";
  expect(renamed.source).toEqual(expected);
  expect(renamed.source.transfer_policy).toEqual({ attempt_timeout_ms: 10000, recovery_destination: "assistant" });
  expect(renamed.source.media_policy).toEqual(initial.source.media_policy);
  expect(renamed.source.tool_visibility_overrides).toEqual({ assistant: { transfer: "full" } });
  expect(renamed.source.participants.assistant).toMatchObject({ transfers: ["human"] });
  const keys = editedKeys(snapshotKeys(initial.source), renamed.source);
  expect(participantRenames(keys)).toBeUndefined();
});

test("an explicit imported ref outside the generator range leaves the counter alone", () => {
  const saved = addParticipant(document(), "p9007199254740992", "agent");
  expect(saved.source.participant_key_sequence).toBeUndefined();
  expect(addParticipantWithDefaults(saved, "agent").key).toBe("p1");
});

test("renaming participant keys preserves relative pressers and rewrites transfer destinations", () => {
  const initial = document();
  initial.source.participants.human!.keypad_actions = { self: { "9": { type: "transfer", participant: "assistant" } }, caller: { "9": { type: "transfer", participant: "caller" } } };
  initial.source.participants.observer!.keypad_actions = { caller: { "3": { type: "variable", section: "human", path: ["human"] } } };
  const staff = renameParticipant(initial, "human", "staff");
  const reception = renameParticipant(staff, "assistant", "reception");
  const customer = renameParticipant(reception, "caller", "customer");
  const { participants } = customer.source;
  expect(participants.staff?.keypad_actions).toEqual({ self: { "9": { type: "transfer", participant: "reception" } }, caller: { "9": { type: "transfer", participant: "customer" } } });
  expect(participants.observer?.keypad_actions).toEqual({ caller: { "3": { type: "variable", section: "human", path: ["human"] } } });
  expect(renameParticipant(customer, "staff", "caller").source.participants.caller?.keypad_actions).toEqual(participants.staff?.keypad_actions);
});

function protectedRoutes() {
  const doc = addParticipant(document(), "billing", "agent");
  for (const key of ["assistant", "observer"]) {
    const owner = agent(doc.source, key);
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
  expect(agent(next.source, "assistant").tools?.data_request?.settings?.protected_transfers).toEqual(["human"]);
  expect(next.source.participants.observer).toEqual(doc.source.participants.observer);
  const none = setTransfer(next, "assistant", "human", false);
  expect(agent(none.source, "assistant").tools?.data_request?.settings?.protected_transfers).toEqual([]);
  const restored = setTransfer(none, "assistant", "billing", true);
  expect(agent(restored.source, "assistant").tools?.data_request?.settings?.protected_transfers).toEqual([]);
});

test("data request requirements follow destination key renames and participant deletion", () => {
  const renamed = renameParticipant(protectedRoutes(), "billing", "accounts");
  const removed = removeParticipant(renamed, "accounts");
  for (const key of ["assistant", "observer"]) {
    expect(agent(renamed.source, key).tools?.data_request?.settings?.protected_transfers).toEqual(["accounts", "human"]);
    expect(agent(removed.source, key).tools?.data_request?.settings?.protected_transfers).toEqual(["human"]);
  }
});

test("removing a destination in participant JSON clears its saved requirement", () => {
  const doc = protectedRoutes();
  const participant = { ...agent(doc.source, "assistant"), transfers: ["human"] };
  const next = applyJson(doc, JSON.stringify(participant), "assistant");
  expect(agent(next.source, "assistant").tools?.data_request?.settings?.protected_transfers).toEqual(["human"]);
});
