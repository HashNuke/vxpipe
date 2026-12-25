import { describe, expect, it } from "vitest";
import { keyAvailable, keypadOptions, variableTargetIssue } from "./keypad-actions";
import type { SourceDocument } from "./types";

const document: SourceDocument = {
  readOnly: false,
  flowDefinition: {
    schema_version: "20261128.01",
    defaults: {
      model_type: "llm",
      capabilities: {
        model_inference: { provider: "fixture", model: "test" },
        text_to_speech: { provider: "morse", model: "morse" },
        speech_to_text: { provider: "morse", model: "morse" },
      },
    },
    participants: {
      intake: { type: "agent", prompt: "", transfers: ["billing", "staff", "removed"],
        variable_permissions: { request: ["read", "write"], private: ["read"] } },
      billing: { type: "agent", name: "Billing", prompt: "" },
      staff: { type: "human", connection: { service: "web", mode: "receive", admission: "transfer" } },
      other: { type: "agent", prompt: "" },
    },
    call_variables: { sections: {
      request: { schema: { type: "object", properties: {
        callback: { type: "boolean" }, address: { type: ["object", "null"], properties: { verified: { type: ["boolean", "null"] } } },
        notes: { type: "string" }, list: { type: "array", items: { type: "object", properties: { hidden: { type: "boolean" } } } },
        mixed: { type: ["boolean", "string"] },
      } } },
      private: { schema: { type: "object", properties: { flag: { type: "boolean" } } } },
      ungranted: { schema: { type: "object", properties: { flag: { type: "boolean" } } } },
    } },
  },
};

describe("keypad options", () => {
  it("offers only boolean leaves in writable objects and preserves their path segments", () => {
    expect(keypadOptions(document, "intake").variables.map(option => option.action)).toEqual([
      { type: "variable", section: "request", path: ["address", "verified"] },
      { type: "variable", section: "request", path: ["callback"] },
    ]);
  });
  it("resolves only existing allowlisted participants, retaining kind and display name", () => {
    expect(keypadOptions(document, "intake").transfers).toEqual([
      { action: { type: "transfer", participant: "billing" }, label: "Billing", kind: "agent" },
      { action: { type: "transfer", participant: "staff" }, label: "staff", kind: "human" },
    ]);
  });
  it("offers a human only the agents in the flow", () => {
    const { transfers, variables } = keypadOptions(document, "staff");
    expect(variables).toEqual([]);
    expect(transfers.map(option => option.label)).toEqual(["Billing", "intake", "other"]);
  });
  it("reserves keys per presser and exempts only the original pair when editing", () => {
    const caller = { key: "9", pressed_by: "caller", type: "transfer", participant: "billing" } as const;
    const staff = { ...caller, pressed_by: "self" } as const;
    expect(keyAvailable([caller], "caller", "9")).toBe(false);
    expect(keyAvailable([caller], "self", "9")).toBe(true);
    expect(keyAvailable([caller, staff], "caller", "9", caller)).toBe(true);
    expect(keyAvailable([caller, staff], "self", "9", caller)).toBe(false);
  });
});


it("explains how a saved variable target became unavailable", () => {
  const issue = (section: string, ...path: string[]) =>
    variableTargetIssue(document, "intake", { type: "variable", section, path });
  expect(issue("private", "flag")).toBe("Write access to this section is required.");
  expect(issue("request", "deleted")).toBe("Variable no longer exists.");
  expect(issue("request", "notes")).toBe("Variable is no longer a boolean variable.");
  expect(issue("request", "address", "verified")).toBeUndefined();
});
