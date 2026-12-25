import { useState } from "react";
import { cleanup, fireEvent, render, screen } from "@testing-library/react";
import { afterEach, expect, test } from "vitest";
import { modelCatalogFixture } from "../modelCatalogFixtures";
import { AgentInspector } from "./agent-inspector";
import { HumanInspector } from "./human-inspector";
import { editorFixture } from "./editorFixtures";
import { parseSourceJson } from "./source-json";
import { applyJson } from "./json-edits";
import { serializeSource } from "./source";
import type { SourceDocument } from "./types";

afterEach(cleanup);
function Harness({ kind = "agent", initial = editorFixture }: { kind?: "agent" | "human"; initial?: SourceDocument }) {
  const [document, onChange] = useState(() => structuredClone(initial));
  const props = { document, onChange, catalog: modelCatalogFixture, lookups: { telephonyServices: [], credentialNames: {}, mcpIntegrations: [] } };
  return <div style={{ height: 800 }}>{kind === "agent" ? <AgentInspector {...props} participantKey="intake" /> : <HumanInspector {...props} participantKey="specialist" />}<output data-testid="source">{serializeSource(document)}</output></div>;
}
const click = (name: string) => fireEvent.click(screen.getByRole("button", { name }));
const fill = (value: string) => fireEvent.change(screen.getByRole("textbox", { name: "Agent JSON" }), { target: { value } });
const flowDefinition = () => parseSourceJson(screen.getByTestId("source").textContent!) as SourceDocument["flowDefinition"];

test("participant JSON edits only that participant and preserves exact option integers", () => {
  render(<Harness />); click("Agent JSON");
  const participant = { ...editorFixture.flowDefinition.participants.intake, prompt: "Updated prompt: Help callers schedule appointments. Ask one clear question at a time, confirm their preferred date, and explain what happens next.", capabilities: { model_inference: { provider: "google", model: "gemini-2.5-flash", options: { limit: "EXACT" }, provider_options: { nested: [true, null] } } } };
  fill(JSON.stringify(participant).replace('"EXACT"', '9007199254740993'));
  expect(flowDefinition()).toEqual(editorFixture.flowDefinition);
  click("Apply JSON");
  expect(flowDefinition()).toEqual({ ...editorFixture.flowDefinition, participants: { ...editorFixture.flowDefinition.participants, intake: { ...participant, capabilities: { ...participant.capabilities, model_inference: { ...participant.capabilities.model_inference, options: { limit: 9007199254740993n } } } } } });
  click("Agent JSON");
  expect(screen.getByRole("textbox", { name: "Prompt" })).toHaveValue("Updated prompt: Help callers schedule appointments. Ask one clear question at a time, confirm their preferred date, and explain what happens next.");
});

test("invalid JSON and invalid participant fields retain source and explain the problem", () => {
  render(<Harness />); click("Agent JSON"); fill('{'); click("Apply JSON");
  expect(screen.getByRole("alert")).toHaveTextContent("valid JSON");
  fill(JSON.stringify({ type: "agent", prompt: "" })); click("Apply JSON");
  expect(screen.getByRole("alert")).toHaveTextContent("prompt");
  expect(flowDefinition()).toEqual(editorFixture.flowDefinition);
  click("Discard JSON changes");
  expect(screen.getByRole("textbox", { name: "Agent JSON" })).toHaveValue(JSON.stringify(editorFixture.flowDefinition.participants.intake, null, 2));
});

test("human destination sidebar provides participant JSON and a Media tab", () => {
  render(<Harness kind="human" />);
  expect(screen.getByRole("tab", { name: "Media" })).toBeInTheDocument();
  click("Agent JSON");
  const key = "specialist";
  const next = { ...editorFixture.flowDefinition.participants[key], description: "JSON description" };
  fill(JSON.stringify(next)); click("Apply JSON");
  expect(flowDefinition().participants[key]).toEqual(next);
});

test("historical participant JSON is viewable and read-only", () => {
  render(<Harness initial={{ ...editorFixture, readOnly: true }} />); click("Agent JSON");
  expect(screen.getByRole("textbox", { name: "Agent JSON" })).toHaveAttribute("readonly");
  expect(screen.queryByRole("button", { name: "Apply JSON" })).not.toBeInTheDocument();
});


test("full JSON cannot change the chosen call direction", () => {
  const outgoing = structuredClone(editorFixture);
  delete outgoing.flowDefinition.incoming_call;
  outgoing.flowDefinition.outgoing_call = { callee: "caller", handled_by: "intake" };
  outgoing.flowDefinition.participants.caller = { type: "human", connection: { service: "office", mode: "dial", admission: "start_call" } };
  expect(() => applyJson(editorFixture, serializeSource(outgoing))).toThrow("Call direction cannot be changed");
  expect(() => applyJson(outgoing, serializeSource(editorFixture))).toThrow("Call direction cannot be changed");
});
