import { storyPhoneNumbers } from "./phone-number-fixtures";
import { useState } from "react";
import { cleanup, fireEvent, render, screen, within } from "@testing-library/react";
import { afterEach, expect, test } from "vitest";
import { FlowLevelInspector } from "./flow-level-inspector";
import { addParticipant, renameParticipant, removeParticipant } from "./participants";
import { HumanInspector } from "./human-inspector";
import { editorFixture } from "./editorFixtures";
import { modelCatalogFixture } from "../modelCatalogFixtures";
import type { KeypadActions } from "./keypad-actions";
import type { SourceDocument } from "./types";
import { validateSource } from "./validation";

afterEach(cleanup);
const lookups = { phoneNumbers: storyPhoneNumbers, telephonyServices: [{ key: "phone", name: "Reception phone", provider: "telnyx" as const }], credentialNames: { deepgram: ["production"] }, mcpIntegrations: [] };
function Harness({ entry = false, initial = editorFixture }: { entry?: boolean; initial?: SourceDocument }) {
  const [document, onChange] = useState(initial);
  const [participantKey, onRenamed] = useState("specialist");
  const props = { document, onChange, issues: validateSource(document.flowDefinition), catalog: modelCatalogFixture, lookups };
  return <>{entry ? <FlowLevelInspector {...props} /> : Object.hasOwn(document.flowDefinition.participants, participantKey) && <HumanInspector {...props} participantKey={participantKey} onRenamed={onRenamed} />}
    <output data-testid="source">{JSON.stringify(document.flowDefinition)}</output></>;
}
const saved = () => JSON.parse(screen.getByTestId("source").textContent!);
async function choose(label: string, option: string | RegExp) {
  fireEvent.keyDown(screen.getByRole("combobox", { name: label }), { key: "ArrowDown" });
  fireEvent.click(await screen.findByRole("option", { name: option }));
}
function outgoing(): SourceDocument {
  const initial = structuredClone(editorFixture);
  delete initial.flowDefinition.incoming_call;
  initial.flowDefinition.outgoing_call = { callee: "caller", handled_by: "intake" };
  initial.flowDefinition.participants.caller = { type: "human", connection: { service: "phone", mode: "dial" } };
  return initial;
}
test.each([
  { entry: true, initial: editorFixture, name: "Incoming connection" },
  { entry: false, initial: editorFixture, name: "Transfer connection" },
  { entry: true, initial: outgoing(), name: "Outgoing connection" },
  { entry: false, initial: outgoing(), name: "Transfer connection" },
])("offers a $name dropdown without an Asterisk inventory (entry $entry)", ({ entry, initial, name }) => {
  render(<Harness entry={entry} initial={initial} />);
  const picker = screen.getByRole("combobox", { name });
  expect(screen.queryByRole("radio", { name: /^(Web|Phone)$/ })).not.toBeInTheDocument();
  fireEvent.keyDown(picker, { key: "ArrowDown" });
  expect(screen.getByRole("option", { name: /Telnyx/ })).toBeVisible();
  expect(screen.getByRole("option", { name: /Twilio/ })).toHaveAttribute("aria-disabled", "true");
  expect(!!screen.queryByRole("option", { name: /WebRTC/ })).toBe(name !== "Outgoing connection");
  expect(saved()).toEqual(initial.flowDefinition);
});

test("entry connection edits preserve incoming admission and remove phone fields when returning to web", async () => {
  render(<Harness entry />);
  expect(saved()).toEqual(editorFixture.flowDefinition);
  expect(screen.getByRole("textbox", { name: "Caller name" })).toHaveValue("caller");
  expect(screen.queryByRole("button", { name: "Delete agent" })).not.toBeInTheDocument();
  await choose("Incoming connection", /Telnyx/);
  fireEvent.click(await screen.findByRole("radio", { name: /Reception/ }));
  fireEvent.click(screen.getByRole("button", { name: "Assign number" }));
  expect(saved().participants.caller.connection).toEqual({ service: "phone", mode: "receive", admission: "start_call", number: "+15550001000" });
  await choose("Incoming connection", /WebRTC/);
  expect(saved().participants.caller.connection).toEqual({ service: "web", mode: "receive", admission: "start_call" });
});
test("outgoing entry offers request or fixed number, never variable or web, and validates its ring timeout", async () => {
  render(<Harness entry initial={outgoing()} />);
  expect(saved()).toEqual(outgoing().flowDefinition);
  expect(screen.getByRole("textbox", { name: "Callee name" })).toHaveValue("caller");
  fireEvent.change(screen.getByRole("spinbutton", { name: "Ring timeout (seconds)" }), { target: { value: "25.6" } });
  expect(saved().outgoing_call.ring_timeout_ms).toBe(25600);
  expect(screen.getByRole("combobox", { name: "Number source" })).toHaveTextContent("Outgoing request (to)");
  await choose("Number source", "Fixed number");
  fireEvent.change(screen.getByRole("textbox", { name: "Phone number" }), { target: { value: "+15550001000" } });
  await choose("Number source", "Outgoing request (to)");
  expect(saved().participants.caller.connection).not.toHaveProperty("number");
  expect(saved().participants.caller.connection).not.toHaveProperty("number_from_variable");
  expect(screen.getByRole("combobox", { name: "Outgoing connection" })).toHaveTextContent("Telnyx");
  fireEvent.change(screen.getByRole("spinbutton", { name: "Ring timeout (seconds)" }), { target: { value: "4.999" } });
  expect(screen.getByRole("spinbutton", { name: "Ring timeout (seconds)" })).toHaveAttribute("aria-invalid", "true");
  fireEvent.change(screen.getByRole("spinbutton", { name: "Ring timeout (seconds)" }), { target: { value: "" } });
  expect(saved().outgoing_call).not.toHaveProperty("ring_timeout_ms");
});
test("Entry opening inherits the call voice and supports text, file and removal", async () => {
  const initial = structuredClone(editorFixture);
  initial.flowDefinition.defaults = { model_type: "llm", capabilities: { model_inference: { provider: "fixture", model: "test" }, text_to_speech: { provider: "deepgram", model: "flux", options: { voice: "hannah" } }, speech_to_text: { provider: "morse", model: "morse" } } };
  render(<Harness entry initial={initial} />);
  await choose("Opening", "Text");
  fireEvent.change(screen.getByRole("textbox", { name: "Opening message" }), { target: { value: "Welcome to reception." } });
  expect(saved().participants.__entry__?.opening).toEqual({ type: "text", text: "Welcome to reception." });
  expect(saved().participants.__entry__).not.toHaveProperty("capabilities");
  await choose("Opening", "Audio file URL");
  fireEvent.change(screen.getByRole("textbox", { name: "Audio file URL" }), { target: { value: "https://example.test/welcome.wav" } });
  expect(saved().participants.__entry__?.opening).toEqual({ type: "file_url", url: "https://example.test/welcome.wav" });
  await choose("Opening", "None");
  expect(saved().participants.__entry__?.opening).toBeUndefined();
});
test("Entry can restore inheritance when its saved override equals the call voice", () => {
  const initial = structuredClone(editorFixture);
  const voice = { provider: "morse", model: "morse" };
  initial.flowDefinition.defaults = { model_type: "llm", capabilities: { text_to_speech: voice } };
  initial.flowDefinition.participants.__entry__ = {
    type: "entry", opening: { type: "text", text: "Welcome" },
    capabilities: { text_to_speech: { ...voice } },
  };
  render(<Harness entry initial={initial} />);
  fireEvent.click(screen.getByRole("button", { name: "Use call voice" }));
  expect(saved().participants.__entry__).toEqual({ type: "entry", opening: { type: "text", text: "Welcome" } });
  expect(screen.getByRole("combobox", { name: "Provider" })).toHaveTextContent("Morse");
});
test("human destinations switch between phone, string variable and web without stale routing fields", async () => {
  render(<Harness />);
  await choose("Transfer connection", /Telnyx/);
  fireEvent.click(await screen.findByRole("radio", { name: /Reception/ }));
  fireEvent.click(screen.getByRole("button", { name: "Use service" }));
  await choose("Call to", "Call variable");
  await choose("Variable section", "appointment");
  await choose("Phone variable", "date");
  expect(saved().participants.specialist.connection).toEqual({ service: "phone", mode: "dial", admission: "transfer", number_from_variable: { section: "appointment", variable: "date" }, caller_id: { type: "number", number: "+15550001000" } });
  await choose("Call to", "Fixed number");
  expect(saved().participants.specialist.connection).not.toHaveProperty("number_from_variable");
  await choose("Transfer connection", /WebRTC/);
  expect(saved().participants.specialist.connection).toEqual({ service: "web", mode: "receive", admission: "transfer" });
});
test("human name edits keep refs, expose duplicates and preserve saved fields", async () => {
  render(<Harness />);
  const name = screen.getByRole("textbox", { name: "Agent name" });
  expect(name).toHaveValue("specialist");
  fireEvent.change(name, { target: { value: "intake" } }); fireEvent.blur(name);
  expect(await screen.findByText("must be unique within the flow")).toBeVisible();
  expect(saved().participants.specialist).toMatchObject({ name: "intake" });
  expect(saved().participants.intake.transfers).toEqual(["specialist"]);
  fireEvent.change(screen.getByRole("textbox", { name: "Agent name" }), { target: { value: "Support desk" } });
  fireEvent.blur(screen.getByRole("textbox", { name: "Agent name" }));
  expect(screen.queryByText("must be unique within the flow")).not.toBeInTheDocument();
  expect(saved().participants.intake.transfers).toEqual(["specialist"]);
  expect(saved().participants.specialist).toMatchObject({ name: "Support desk", description: editorFixture.flowDefinition.participants.specialist!.description });
  expect(screen.queryByRole("textbox", { name: "Description" })).not.toBeInTheDocument();
  fireEvent.change(screen.getByRole("textbox", { name: "Private briefing" }), { target: { value: "A caller needs your help." } });
  expect(saved().participants.specialist).toMatchObject({ name: "Support desk", description: editorFixture.flowDefinition.participants.specialist!.description, transfer_notice: "A caller needs your help." });
  expect(screen.queryByRole("spinbutton", { name: "Transfer attempt timeout (seconds)" })).not.toBeInTheDocument();
});
test("deleting a human destination confirms removal and cleans transfer references", async () => {
  render(<Harness />);
  fireEvent.click(screen.getByRole("button", { name: "Delete agent" }));
  expect(saved().participants).toHaveProperty("specialist");
  fireEvent.click(within(await screen.findByRole("dialog")).getByRole("button", { name: "Delete agent" }));
  expect(saved().participants).not.toHaveProperty("specialist");
  expect(saved().participants.intake.transfers).toEqual([]);
});
test("human Models show briefing voice and speech recognition and edit only the selected participant", async () => {
  const initial = structuredClone(editorFixture);
  initial.flowDefinition.defaults = { model_type: "llm", capabilities: { model_inference: { provider: "fixture", model: "test" }, text_to_speech: { provider: "morse", model: "morse" }, speech_to_text: { provider: "deepgram", model: "flux-general-multi" } } };
  render(<Harness initial={initial} />);
  fireEvent.mouseDown(screen.getByRole("tab", { name: "Models" }), { button: 0 });
  expect(screen.getAllByRole("region").map((region) => region.getAttribute("aria-label"))).toEqual(["Text to speech", "Speech to text"]);
  const tts = within(screen.getByRole("region", { name: "Text to speech" }));
  expect(tts.getByText(/private briefing/i)).toBeVisible();
  const stt = within(screen.getByRole("region", { name: "Speech to text" }));
  expect(stt.getByRole("combobox", { name: "Provider" })).toHaveTextContent("Deepgram");
  expect(stt.getByRole("combobox", { name: "Model" })).toHaveTextContent("Flux General Multilingual");
  fireEvent.keyDown(stt.getByRole("combobox", { name: "Provider" }), { key: "ArrowDown" });
  fireEvent.click(await screen.findByRole("option", { name: "Cartesia" }));
  expect(saved().participants.specialist.capabilities.speech_to_text.model).toBe("ink-2");
  expect(saved().defaults).toEqual(initial.flowDefinition.defaults);
  expect(screen.queryByText("Participant override")).not.toBeInTheDocument();
  fireEvent.keyDown(stt.getByRole("combobox", { name: "Provider" }), { key: "ArrowDown" });
  fireEvent.click(await screen.findByRole("option", { name: "Deepgram" }));
  expect(saved().participants.specialist).not.toHaveProperty("capabilities");
  expect(stt.getByRole("combobox", { name: "Provider" })).toHaveTextContent("Deepgram");
  fireEvent.mouseDown(screen.getByRole("tab", { name: "Media" }), { button: 0 });
  await choose("Record audio", "Don't record");
  expect(saved().participants.specialist.while_present).toEqual({ record_audio: false });
});
test("read-only entry and destination inspectors preserve source and disable all edits", () => {
  const initial = { ...editorFixture, readOnly: true };
  const view = render(<Harness initial={initial} />);
  for (const role of ["textbox", "combobox", "spinbutton", "radio"] as const) for (const control of screen.queryAllByRole(role)) expect(control).toBeDisabled();
  expect(screen.getByRole("button", { name: "Delete agent" })).toBeDisabled();
  view.unmount(); render(<Harness entry initial={initial} />);
  expect(screen.getByRole("combobox", { name: "Opening" })).toBeDisabled();
  expect(saved()).toEqual(initial.flowDefinition);
});

test("participant forms omit descriptions and preserve saved values when editing other fields", async () => {
  const view = render(<Harness />);
  expect(screen.queryByRole("textbox", { name: "Description" })).not.toBeInTheDocument();
  fireEvent.change(screen.getByRole("textbox", { name: "Private briefing" }), { target: { value: "" } });
  expect(saved().participants.specialist.description).toBe(editorFixture.flowDefinition.participants.specialist!.description);
  expect(saved().participants.specialist).not.toHaveProperty("transfer_notice");
  view.unmount();
  const initial = structuredClone(editorFixture);
  initial.flowDefinition.participants.caller!.description = "Saved caller context";
  initial.flowDefinition.participants.specialist = { type: "human", connection: { service: "web", mode: "receive", admission: "start_call" } };
  render(<Harness entry initial={initial} />);
  expect(screen.queryByRole("textbox", { name: "Description" })).not.toBeInTheDocument();
  await choose("Handled by", "specialist");
  expect(saved().incoming_call.handled_by).toBe("specialist");
  expect(saved().participants.caller.description).toBe("Saved caller context");
});

test("opening a saved document preserves nullable fields, omitted admission and Entry opening", () => {
  const initial = outgoing();
  initial.readOnly = true;
  initial.flowDefinition.participants.__entry__ = { type: "entry", opening: { type: "text", text: "Welcome" } };
  initial.flowDefinition.participants.caller!.description = null;
  const view = render(<Harness entry initial={initial} />);
  expect(screen.getByRole("textbox", { name: "Opening message" })).toHaveValue("Welcome");
  expect(screen.getByRole("combobox", { name: "Opening" })).toHaveTextContent("Text");
  expect(saved()).toEqual(initial.flowDefinition);
  view.unmount();
  const cleared = structuredClone(initial);
  delete cleared.flowDefinition.participants.__entry__;
  render(<Harness entry initial={cleared} />);
  expect(screen.getByRole("combobox", { name: "Opening" })).toHaveTextContent("None");
  expect(saved()).toEqual(cleared.flowDefinition);
});

test("an inherited provider absent from the catalog stays visible without changing saved source", () => {
  const initial = structuredClone(editorFixture);
  initial.flowDefinition.defaults = { model_type: "llm", capabilities: { model_inference: { provider: "fixture", model: "test" }, text_to_speech: { provider: "morse", model: "morse" }, speech_to_text: { provider: "__proto__", model: "saved" } } };
  render(<Harness initial={initial} />);
  fireEvent.mouseDown(screen.getByRole("tab", { name: "Models" }), { button: 0 });
  const stt = within(screen.getByRole("region", { name: "Speech to text" }));
  expect(stt.getByRole("combobox", { name: "Provider" })).toHaveTextContent("__proto__ (saved)");
  expect(stt.getByRole("combobox", { name: "Model" })).toHaveTextContent("saved (saved)");
  expect(saved()).toEqual(initial.flowDefinition);
});

test("entry owns incoming handler selection and excludes the caller", async () => {
  const initial = structuredClone(editorFixture);
  initial.flowDefinition.participants.reception = { type: "human", connection: { service: "web", mode: "receive", admission: "start_call" } };
  initial.flowDefinition.participants.phone = { type: "human", connection: { service: "phone", mode: "dial", number: "+15550001000" } };
  render(<Harness entry initial={initial} />);
  fireEvent.keyDown(screen.getByRole("combobox", { name: "Handled by" }), { key: "ArrowDown" });
  expect(screen.queryByRole("option", { name: "caller" })).not.toBeInTheDocument();
  for (const name of ["specialist"]) {
    expect(screen.getByRole("option", { name: `${name} (Transfers only)` })).toHaveAttribute("aria-disabled", "true");
  }
  fireEvent.click(await screen.findByRole("option", { name: "reception" }));
  expect(saved().incoming_call.handled_by).toBe("reception");
});

test("outgoing entry can select only agent handlers", async () => {
  const initial = outgoing();
  initial.flowDefinition.participants.reviewer = { type: "agent", prompt: "Review" };
  render(<Harness entry initial={initial} />);
  fireEvent.keyDown(screen.getByRole("combobox", { name: "Handled by" }), { key: "ArrowDown" });
  expect(screen.queryByRole("option", { name: "specialist" })).not.toBeInTheDocument();
  fireEvent.click(await screen.findByRole("option", { name: "reviewer" }));
  expect(saved().outgoing_call.handled_by).toBe("reviewer");
});

test("deleting Agent 9 preserves Caller 9 on the same human", () => {
  const initial = structuredClone(editorFixture);
  initial.flowDefinition.participants.specialist!.keypad_actions = { caller: { "9": { type: "transfer", participant: "intake" } }, self: { "9": { type: "transfer", participant: "intake" } } };
  render(<Harness initial={initial} />);
  fireEvent.mouseDown(screen.getByRole("tab", { name: "Data" }), { button: 0 });
  expect(screen.getAllByRole("button", { name: /^Edit .* key/ }).map(button => button.getAttribute("aria-label")))
    .toEqual(["Edit Caller key 9", "Edit Agent key 9"]);
  fireEvent.click(screen.getByRole("button", { name: "Delete Agent key 9" }));
  expect(saved().participants.specialist.keypad_actions).toEqual({ caller: initial.flowDefinition.participants.specialist!.keypad_actions.caller });
});

test("removed destinations remain visible on their keypad row", () => {
  const initial = structuredClone(editorFixture);
  initial.flowDefinition.participants.former = { type: "agent", prompt: "" };
  const actions = { caller: { "9": { type: "transfer", participant: "former" } } } satisfies KeypadActions;
  initial.flowDefinition.participants.specialist!.keypad_actions = actions;
  render(<Harness initial={removeParticipant(initial, "former")} />);
  fireEvent.mouseDown(screen.getByRole("tab", { name: "Data" }), { button: 0 });
  expect(screen.getByText("Missing agent.")).toBeVisible();
  expect(saved().participants.specialist.keypad_actions).toEqual(actions);
});

test("choosing Agent saves self and reopens with Agent selected", () => {
  const initial = structuredClone(editorFixture);
  initial.flowDefinition.participants.specialist!.keypad_actions = { caller: { "9": { type: "transfer", participant: "intake" } } };
  render(<Harness initial={initial} />);
  fireEvent.mouseDown(screen.getByRole("tab", { name: "Data" }), { button: 0 });
  fireEvent.click(screen.getByRole("button", { name: "Edit Caller key 9" }));
  fireEvent.click(screen.getByRole("radio", { name: "Agent" }));
  fireEvent.click(screen.getByRole("button", { name: "Save" }));
  expect(saved().participants.specialist.keypad_actions).toEqual({ self: { "9": { type: "transfer", participant: "intake" } } });
  fireEvent.click(screen.getByRole("button", { name: "Edit Agent key 9" }));
  expect(screen.getByRole("radio", { name: "Agent" })).toBeChecked();
});

test("briefing picker inserts nested variables from a section without grants as editable Liquid", () => {
  const initial = structuredClone(editorFixture);
  initial.flowDefinition.call_variables!.sections!.staff = { schema: { type: "object", properties: {
    contact: { type: "object", properties: { name: { type: "string" } } }
  } } };
  render(<Harness initial={initial} />);
  const field = screen.getByRole("textbox", { name: "Private briefing" });
  fireEvent.change(field, { target: { value: "" } });
  fireEvent.click(screen.getByRole("button", { name: "Insert variable" }));
  fireEvent.click(screen.getByRole("option", { name: /staff\.contact\.name/ }));
  expect(saved().participants.specialist.transfer_notice).toBe("{{ staff.contact.name }}");
  expect(field).toHaveAccessibleDescription(/unset.*empty/i);
  fireEvent.change(field, { target: { value: "{{ missing.name }}" } });
  expect(field).toHaveAccessibleDescription(/declared variable paths/);
});

test("moving an action preserves its sibling and reserves the sibling's digit", () => {
  const initial = structuredClone(editorFixture);
  const target = { type: "transfer", participant: "intake" } as const;
  initial.flowDefinition.participants.specialist!.keypad_actions = { caller: { "1": target, "9": target } };
  render(<Harness initial={initial} />);
  fireEvent.mouseDown(screen.getByRole("tab", { name: /Data/ }), { button: 0 });
  fireEvent.click(screen.getByRole("button", { name: "Edit Caller key 9" }));
  const dialog = within(screen.getByRole("dialog"));
  expect(dialog.getByRole("radio", { name: "1" })).toBeDisabled();
  fireEvent.click(dialog.getByRole("radio", { name: "#" }));
  fireEvent.click(dialog.getByRole("button", { name: "Save" }));
  expect(saved().participants.specialist.keypad_actions).toEqual({ caller: { "1": target, "#": target } });
});

test("the briefing issue belongs to the field and has no separate tab summary", () => {
  const initial = structuredClone(editorFixture);
  const human = initial.flowDefinition.participants.specialist!;
  if (human.type === "human") human.transfer_notice = "{{ missing.name }}";
  render(<Harness initial={initial} />);
  expect(screen.getByRole("textbox", { name: "Private briefing" })).toHaveAttribute("aria-invalid", "true");
  expect(screen.queryByRole("region", { name: "Other issues in this tab" })).not.toBeInTheDocument();
});

test("a malformed saved keypad row remains visible and can be removed without dropping valid rows", () => {
  const initial = structuredClone(editorFixture);
  const valid = { type: "transfer", participant: "intake" };
  initial.flowDefinition.participants.specialist!.keypad_actions = JSON.parse(JSON.stringify({ caller: { "1": null, "9": valid } }));
  render(<Harness initial={initial} />);
  fireEvent.mouseDown(screen.getByRole("tab", { name: /Data/ }), { button: 0 });
  expect(screen.getByText("must be an object")).toBeVisible();
  fireEvent.click(screen.getByRole("button", { name: "Delete keypad action 1" }));
  expect(saved().participants.specialist.keypad_actions).toEqual({ caller: { "9": valid } });
});

test("transfer-admitted briefing shows an info tooltip for mouse and keyboard", async () => {
  render(<Harness />);
  const info = screen.getByRole("button", { name: "About private briefing" });
  expect(info).toBeVisible();
  fireEvent.click(info);
  expect(await screen.findByText("Spoken privately to this person before they join the caller.")).toBeVisible();
  fireEvent.blur(info);
  fireEvent.focus(info);
  expect(await screen.findByText("Spoken privately to this person before they join the caller.")).toBeVisible();
});

test("private briefing is hidden for non-transfer humans", () => {
  const initial = structuredClone(editorFixture);
  const human = initial.flowDefinition.participants.specialist!;
  if (human.type === "human") human.connection = { service: "web", mode: "receive", admission: "start_call" };
  render(<Harness initial={initial} />);
  expect(screen.queryByRole("textbox", { name: "Private briefing" })).not.toBeInTheDocument();
  expect(screen.queryByRole("button", { name: "About private briefing" })).not.toBeInTheDocument();
});

test("phone briefing shows the automatic press-1 note, web does not", () => {
  const phoneInitial = structuredClone(editorFixture);
  const human = phoneInitial.flowDefinition.participants.specialist!;
  if (human.type === "human") {
    human.connection = { service: "telnyx", mode: "dial", admission: "transfer", number: "+15550001000" };
    delete human.transfer_notice;
  }
  const view = render(<Harness initial={phoneInitial} />);
  expect(screen.getByRole("textbox", { name: "Private briefing" })).toBeInTheDocument();
  expect(screen.getByText("Automatically added at the end: “Please press 1 to connect the call”.")).toBeVisible();
  fireEvent.change(screen.getByRole("textbox", { name: "Private briefing" }), { target: { value: "Custom help." } });
  expect(screen.getByText("Automatically added at the end: “Please press 1 to connect the call”.")).toBeVisible();
  view.unmount();
  render(<Harness />);
  expect(screen.queryByText(/Automatically added at the end/)).not.toBeInTheDocument();
});

test("the private briefing describes acceptance only for ordinary transfers", async () => {
  const initial = structuredClone(editorFixture);
  initial.flowDefinition.participants.specialist = { type: "human", connection: { mode: "dial", service: "phone", number: "+15550001234" } };
  render(<Harness initial={initial} />);
  fireEvent.change(screen.getByLabelText("Ring for"),{target:{value:"20"}});
  expect(saved().participants.specialist.connection.ring_timeout_ms).toBe(20000);
  expect(screen.queryByText("If unanswered")).toBeNull();
  expect(screen.getByText(/Only transfers require/i)).toBeVisible();
  await choose("Transfer connection", /WebRTC/);
  expect(screen.queryByText("Ring for")).toBeNull();
  expect(screen.queryByText(/Only transfers require/i)).toBeNull();
});

test("selecting a staff phone explicitly enables automatic dialing and owns a single backup", async () => {
  const initial = structuredClone(editorFixture);
  initial.flowDefinition.participants.phone = {type:"human",connection:{mode:"dial",service:"phone",number:"+15550001004",caller_id:{type:"number",number:"+15550001001"}}};
  render(<Harness entry initial={initial} />);
  await choose("Handled by","phone");
  expect(saved().incoming_call.phone_handler).toEqual({});
  await choose("If unanswered",/intake/i);
  expect(saved().incoming_call.phone_handler).toEqual({fallback:"intake"});
  expect(validateSource(saved()).filter(x=>x.path[0]==="incoming_call")).toEqual([]);
  await choose("Handled by",/intake/i);
  expect(saved().incoming_call).not.toHaveProperty("phone_handler");
});

test("staff routing validates distinct fixed targets, time and backup references", () => {
  const initial = structuredClone(editorFixture);
  const flowDefinition = initial.flowDefinition;
  flowDefinition.participants.phone = {type:"human",connection:{mode:"dial",service:"phone",number:"+15550001004",ring_timeout_ms:20000,caller_id:{type:"number",number:"+15550001001"}}};
  flowDefinition.incoming_call = {caller:"caller",handled_by:"phone",phone_handler:{fallback:"intake"}};
  const problems = () => validateSource(flowDefinition).map(x=>x.path.join("."));
  expect(problems()).not.toContain("incoming_call.phone_handler");
  expect(problems()).not.toContain("participants.phone.connection.ring_timeout_ms");
  const renamed = renameParticipant(initial,"intake","front");
  expect(renamed.flowDefinition.incoming_call?.phone_handler?.fallback).toBe("front");
  expect(validateSource(removeParticipant(renamed,"front").flowDefinition).map(x=>x.path.join("."))).toContain("incoming_call.phone_handler.fallback");
  const reused = addParticipant(removeParticipant(renamed,"front"),"front","agent");
  expect(validateSource(reused.flowDefinition).map(x=>x.path.join("."))).toContain("incoming_call.phone_handler.fallback");
  flowDefinition.incoming_call.phone_handler = {fallback:"phone"};
  flowDefinition.participants.phone.connection.ring_timeout_ms=5500;
  expect(problems()).toContain("participants.phone.connection.ring_timeout_ms");
  expect(problems()).toContain("incoming_call.phone_handler.fallback");
});

test("repair a single legacy staff phone by explicitly selecting it again",async () => {
  const initial = structuredClone(editorFixture);
  delete initial.flowDefinition.participants.intake;
  initial.flowDefinition.participants.specialist = {type:"human",connection:{service:"phone",mode:"dial",number:"+15555550199"}};
  initial.flowDefinition.incoming_call = {caller:"caller",handled_by:"specialist"};
  render(<Harness entry initial={initial}/>);
  expect(saved().incoming_call).not.toHaveProperty("phone_handler");
  await choose("Handled by","specialist");
  expect(saved().incoming_call.phone_handler).toEqual({});
});

test.each([{},null,42])("reselect the only agent to clear incompatible settings %j",async route => {
  const initial = structuredClone(editorFixture);
  Reflect.set(initial.flowDefinition.incoming_call!, "phone_handler", route);
  render(<Harness entry initial={initial}/>);
  await choose("Handled by",/intake/i);
  expect(saved().incoming_call).not.toHaveProperty("phone_handler");
});

test.each([null,""])("repair an invalid saved fallback %j with End call",async fallback => {
  const initial = structuredClone(editorFixture);
  delete initial.flowDefinition.participants.intake;
  initial.flowDefinition.participants.specialist = {type:"human",connection:{service:"phone",mode:"dial",number:"+15555550199"}};
  initial.flowDefinition.incoming_call = {caller:"caller",handled_by:"specialist",phone_handler:{fallback:fallback as string}};
  render(<Harness entry initial={initial}/>);
  await choose("If unanswered","End call");
  expect(saved().incoming_call.phone_handler).toEqual({});
});
