import "@testing-library/jest-dom/vitest";
import { cleanup, fireEvent, render, screen, waitFor, within } from "@testing-library/react";
import { useState } from "react";
import { afterEach, expect, test, vi } from "vitest";
import { validateSource } from "./validation";
import { editorFixture } from "./editorFixtures";
import { HumanInspector } from "./human-inspector";
import { AdvancedPanel } from "./advanced-panel";
import { ConnectionPicker } from "./connection-picker";
import { PhoneConnectionDialog } from "./phone-connection-dialog";
import { modelCatalogFixture } from "../modelCatalogFixtures";
import { storyPhoneNumbers } from "./phone-number-fixtures";
import type { PhoneNumberLoader } from "./inspectorTypes";
import { isDraftIssueCode, isPublishBlockingIssue, publishBlockingIssues } from "./draft-issues";
import { backendIssues } from "./issues";

afterEach(cleanup);

function transferPhoneBase() {
  const flowDefinition = structuredClone(editorFixture.flowDefinition);
  flowDefinition.incoming_call = { caller: "caller", handled_by: "intake" };
  flowDefinition.participants.caller = {
    type: "human",
    connection: { service: "telnyx", mode: "receive", admission: "start_call", number: "+15550001000" },
  };
  flowDefinition.participants.specialist = {
    type: "human",
    description: "Appointment specialist",
    connection: { service: "telnyx", mode: "dial", admission: "transfer", number: "+15550002000" },
    transfer_notice: "Please help.",
  };
  return flowDefinition;
}

test("H1/H2: transfer timeout lives in Call settings, not in human Connection tab", () => {
  const lookups = { phoneNumbers: storyPhoneNumbers, telephonyServices: [{ key: "phone", name: "Reception phone", provider: "telnyx" as const }], credentialNames: {}, mcpIntegrations: [] };
  const initial = structuredClone(editorFixture);
  const humanProps = { document: initial, onChange: () => {}, issues: validateSource(initial.flowDefinition), catalog: modelCatalogFixture, lookups, participantKey: "specialist" };
  const { unmount } = render(<HumanInspector {...humanProps} />);
  expect(screen.queryByRole("spinbutton", { name: "Transfer attempt timeout (seconds)" })).not.toBeInTheDocument();
  unmount();
  cleanup();
  const advancedProps = { document: initial, onChange: () => {}, issues: validateSource(initial.flowDefinition) };
  render(<AdvancedPanel {...advancedProps} />);
  expect(screen.getByRole("spinbutton", { name: "Transfer attempt timeout (seconds)" })).toBeInTheDocument();
});

test("caller_id required on transfer staff phone", () => {
  const flowDefinition = transferPhoneBase();
  const issues = validateSource(flowDefinition);
  expect(issues).toContainEqual(
    expect.objectContaining({ code: "caller_id_required", path: ["participants", "specialist", "connection", "caller_id"] }),
  );
});

test("incoming_number valid when incoming is fixed phone on same service", () => {
  const flowDefinition = transferPhoneBase();
  const specialist = flowDefinition.participants.specialist!;
  if (specialist.type !== "human") throw new Error("expected human");
  specialist.connection.caller_id = { type: "incoming_number" } as never;
  expect(validateSource(flowDefinition).filter((i) => JSON.stringify(i.path) === JSON.stringify(["participants", "specialist", "connection", "caller_id"]))).toEqual([]);
});

test("explicit number valid", () => {
  const flowDefinition = transferPhoneBase();
  const specialist = flowDefinition.participants.specialist!;
  if (specialist.type !== "human") throw new Error("expected human");
  specialist.connection.caller_id = { type: "number", number: "+15550003000" } as never;
  expect(validateSource(flowDefinition).filter((i) => JSON.stringify(i.path) === JSON.stringify(["participants", "specialist", "connection", "caller_id"]))).toEqual([]);
});

test("invalid E.164 is editable caller_id_invalid", () => {
  const flowDefinition = transferPhoneBase();
  const specialist = flowDefinition.participants.specialist!;
  if (specialist.type !== "human") throw new Error("expected human");
  specialist.connection.caller_id = { type: "number", number: "555" } as never;
  expect(validateSource(flowDefinition)).toContainEqual(
    expect.objectContaining({ code: "caller_id_invalid", path: ["participants", "specialist", "connection", "caller_id"] }),
  );
});

test("incoming_number with web caller is incoming_unavailable", () => {
  const flowDefinition = transferPhoneBase();
  flowDefinition.participants.caller = { type: "human", connection: { service: "web", mode: "receive", admission: "start_call" } };
  const specialist = flowDefinition.participants.specialist!;
  if (specialist.type !== "human") throw new Error("expected human");
  specialist.connection.caller_id = { type: "incoming_number" } as never;
  expect(validateSource(flowDefinition)).toContainEqual(
    expect.objectContaining({ code: "caller_id_incoming_unavailable", path: ["participants", "specialist", "connection", "caller_id"] }),
  );
});

test("caller_id on receive connection is malformed", () => {
  const flowDefinition = transferPhoneBase();
  const caller = flowDefinition.participants.caller!;
  if (caller.type !== "human") throw new Error("expected human");
  (caller.connection as Record<string, unknown>).caller_id = { type: "incoming_number" };
  expect(validateSource(flowDefinition)).toContainEqual(
    expect.objectContaining({ code: "invalid_flow", path: ["participants", "caller", "connection", "caller_id"] }),
  );
});

test("outgoing callee has no caller-id control", () => {
  const flowDefinition = structuredClone(editorFixture.flowDefinition);
  delete flowDefinition.incoming_call;
  flowDefinition.outgoing_call = { callee: "caller", handled_by: "intake" };
  flowDefinition.participants.caller = { type: "human", connection: { service: "telnyx", mode: "dial", admission: "start_call" } };
  const issues = validateSource(flowDefinition);
  // No required caller_id on the outgoing callee; field present would be malformed.
  expect(issues.filter((i) => JSON.stringify(i.path) === JSON.stringify(["participants", "caller", "connection", "caller_id"]))).toEqual([]);
  const withField = structuredClone(flowDefinition);
  const callee = withField.participants.caller!;
  if (callee.type !== "human") throw new Error("expected human");
  (callee.connection as Record<string, unknown>).caller_id = { type: "number", number: "+15550003000" };
  expect(validateSource(withField)).toContainEqual(
    expect.objectContaining({ code: "invalid_flow", path: ["participants", "caller", "connection", "caller_id"] }),
  );
});

test("draft classification keeps caller_id editable and inventory retryable for publish", () => {
  for (const code of ["caller_id_required", "caller_id_invalid", "caller_id_incoming_unavailable", "caller_id_not_in_inventory"]) {
    expect(isDraftIssueCode(code)).toBe(true);
  }
  expect(isDraftIssueCode("invalid_flow")).toBe(false);
  expect(isPublishBlockingIssue({ code: "caller_id_not_in_inventory" } as never)).toBe(false);
  expect(isPublishBlockingIssue({ code: "caller_id_required" } as never)).toBe(true);
  expect(publishBlockingIssues([
    { code: "caller_id_not_in_inventory", path: ["participants", "specialist", "connection", "caller_id"], reason: "notin" },
  ])).toEqual([]);
  const backendOnly = backendIssues(editorFixture.flowDefinition, {
    status: 409,
    error: {
      code: "flow_not_publishable",
      reason: "x",
      validationErrors: [
        { code: "caller_id_not_in_inventory", path: ["participants", "specialist", "connection", "caller_id"], reason: "notin" },
        { code: "caller_id_required", path: ["participants", "other", "connection", "caller_id"], reason: "req" },
      ],
    },
  });
  expect(backendOnly.map((i) => i.code).sort()).toEqual(["caller_id_not_in_inventory", "caller_id_required"]);
});

function chooseTransfer(name: RegExp) {
  fireEvent.click(screen.getByRole("combobox", { name: "Transfer connection" }));
  fireEvent.click(screen.getByRole("option", { name }));
}

test("transfer phone shows the required caller ID issue on the connection picker", () => {
  const flowDefinition = transferPhoneBase();
  const issues = validateSource(flowDefinition);
  function Harness() {
    const [document, onChange] = useState({ ...editorFixture, flowDefinition: structuredClone(flowDefinition) });
    return (
      <>
        <ConnectionPicker document={document} onChange={onChange} participantKey="specialist" services={[{ key: "telnyx", name: "Telnyx", provider: "telnyx" as const }]} issues={issues} />
        <output data-testid="source">{JSON.stringify(document.flowDefinition.participants.specialist)}</output>
      </>
    );
  }
  render(<Harness />);
  expect(screen.getByRole("combobox", { name: "Transfer connection" })).toHaveTextContent("Choose caller ID");
  expect(screen.getByText("Choose a caller ID (Call from) for this transfer.")).toBeInTheDocument();
});

test("web conversion clears caller_id and outgoing has no Call from", async () => {
  const flowDefinition = transferPhoneBase();
  const specialist = flowDefinition.participants.specialist!;
  if (specialist.type !== "human") throw new Error("expected human");
  specialist.connection.caller_id = { type: "incoming_number" } as never;
  function Harness() {
    const [document, onChange] = useState({ ...editorFixture, flowDefinition: structuredClone(flowDefinition) });
    return (
      <>
        <ConnectionPicker document={document} onChange={onChange} participantKey="specialist" services={[{ key: "telnyx", name: "Telnyx", provider: "telnyx" as const }]} issues={validateSource(document.flowDefinition)} />
        <output data-testid="source">{JSON.stringify(document.flowDefinition.participants.specialist)}</output>
      </>
    );
  }
  render(<Harness />);
  expect(screen.getByRole("combobox", { name: "Transfer connection" })).toHaveTextContent("+15550001000 (incoming)");
  chooseTransfer(/WebRTC/);
  const saved = JSON.parse(screen.getByTestId("source").textContent!);
  expect(saved.connection).not.toHaveProperty("caller_id");
  expect(screen.queryByRole("combobox", { name: "Call from" })).not.toBeInTheDocument();
});

test("caller-ID picker keeps assigned numbers selectable and loads for dial", async () => {
  const loader = vi.fn<PhoneNumberLoader>().mockResolvedValue({
    numbers: [
      { id: "1", number: "+15550000001", name: "Support", available: false, assignedTo: ["Published reception"] },
      { id: "2", number: "+15550000002", name: "Office", available: true, assignedTo: [] },
    ],
    nextPage: null,
  });
  render(
    <PhoneConnectionDialog
      services={[{ key: "telnyx", name: "Telnyx", provider: "telnyx" }]}
      currentService="telnyx"
      incoming={false}
      callerIdMode
      loadNumbers={loader}
      onCancel={() => {}}
      onSelect={() => {}}
    />,
  );
  const assigned = await screen.findByRole("radio", { name: /Support/ });
  expect(assigned).toBeEnabled();
  expect(screen.getByText("In use · selectable")).toBeInTheDocument();
  expect(screen.getByText("Numbers assigned to inbound routes stay selectable as caller ID.")).toBeInTheDocument();
  fireEvent.click(assigned);
  expect(screen.getByRole("button", { name: "Use number" })).toBeEnabled();
  expect(loader.mock.calls[0]?.slice(0, 3)).toEqual(["telnyx", "", null]);
});

test("service choice defaults Call from to incoming_number when valid, preserves explicit and cancel", async () => {
  const base = transferPhoneBase();
  // Specialist starts web (no caller_id); incoming is phone on telnyx.
  base.participants.specialist = {
    type: "human",
    connection: { service: "web", mode: "receive", admission: "transfer" },
  };
  function Harness() {
    const [document, onChange] = useState({ ...editorFixture, flowDefinition: structuredClone(base) });
    return (
      <>
        <ConnectionPicker
          document={document}
          onChange={onChange}
          participantKey="specialist"
          services={[
            { key: "telnyx", name: "Telnyx", provider: "telnyx" as const },
            { key: "twilio", name: "Twilio", provider: "twilio" as const },
          ]}
          issues={validateSource(document.flowDefinition)}
        />
        <output data-testid="source">{JSON.stringify(document.flowDefinition.participants.specialist)}</output>
      </>
    );
  }
  render(<Harness />);
  chooseTransfer(/Telnyx/);
  const dialog = within(screen.getByRole("dialog", { name: "Telnyx phone connection" }));
  expect(dialog.getByRole("combobox", { name: "Call from" })).toHaveTextContent("Incoming number · +15550001000");
  fireEvent.click(screen.getByRole("button", { name: "Cancel" }));
  expect(JSON.parse(screen.getByTestId("source").textContent!).connection.service).toBe("web");
  chooseTransfer(/Telnyx/);
  fireEvent.click(screen.getByRole("button", { name: "Use service" }));
  await waitFor(() => {
    const saved = JSON.parse(screen.getByTestId("source").textContent!);
    expect(saved.connection.caller_id).toEqual({ type: "incoming_number" });
  });
});

test("explicit caller_id is retained on reopen and service dialog", async () => {
  const base = transferPhoneBase();
  const specialist = base.participants.specialist!;
  if (specialist.type !== "human") throw new Error("expected human");
  specialist.connection.caller_id = { type: "number", number: "+15550003000" } as never;
  function Harness() {
    const [document, onChange] = useState({ ...editorFixture, flowDefinition: structuredClone(base) });
    return (
      <>
        <ConnectionPicker
          document={document}
          onChange={onChange}
          participantKey="specialist"
          services={[
            { key: "telnyx", name: "Telnyx", provider: "telnyx" as const },
            { key: "twilio", name: "Twilio", provider: "twilio" as const },
          ]}
          issues={validateSource(document.flowDefinition)}
        />
        <output data-testid="source">{JSON.stringify(document.flowDefinition.participants.specialist)}</output>
      </>
    );
  }
  render(<Harness />);
  expect(screen.getByRole("combobox", { name: "Transfer connection" })).toHaveTextContent("+15550003000");
  chooseTransfer(/Telnyx/);
  expect(screen.getByRole("combobox", { name: "Call from" })).toHaveTextContent("Another number");
  fireEvent.click(screen.getByRole("button", { name: "Cancel" }));
  expect(JSON.parse(screen.getByTestId("source").textContent!).connection.caller_id).toEqual({ type: "number", number: "+15550003000" });
  chooseTransfer(/Telnyx/);
  fireEvent.click(screen.getByRole("button", { name: "Use service" }));
  await waitFor(() => {
    expect(JSON.parse(screen.getByTestId("source").textContent!).connection.caller_id).toEqual({ type: "number", number: "+15550003000" });
  });
});

test("H4b publish stays enabled for inventory-only findings", async () => {
  const { FlowEditorHeader } = await import("./editor-header");
  const callbacks = { onEditFlowName: () => {}, onSaveDraft: () => {}, onPublish: () => {}, onShowIssues: () => {} };
  const inventoryOnly = [{ code: "caller_id_not_in_inventory", path: ["participants", "specialist", "connection", "caller_id"], reason: "notin" }];
  const { unmount } = render(<FlowEditorHeader backHref="/flows" revision={3} issueCount={1} allIssues={inventoryOnly} {...callbacks} />);
  expect(screen.getByRole("button", { name: "Publish" })).toBeEnabled();
  unmount();
  cleanup();
  render(
    <FlowEditorHeader
      backHref="/flows"
      revision={3}
      issueCount={2}
      allIssues={[
        ...inventoryOnly,
        { code: "caller_id_required", path: ["participants", "other", "connection", "caller_id"], reason: "req" },
      ]}
      {...callbacks}
    />,
  );
  expect(screen.getByRole("button", { name: "Publish" })).toBeDisabled();
});

test("editor save allows caller_id drafts, publish blocks except inventory-only", async () => {
  const { createEditorState, editorReducer } = await import("./editor-state");
  const { parseSource } = await import("./source");
  const { modelCatalogFixture } = await import("../modelCatalogFixtures");
  const base = transferPhoneBase();
  const missingDoc = parseSource(JSON.stringify(base));
  const missingState = createEditorState({ document: missingDoc });
  expect(missingState.clientIssues.some((i) => i.code === "caller_id_required")).toBe(true);
  expect(editorReducer(missingState, { type: "start", action: "save" }, modelCatalogFixture).pending).toBeDefined();
  expect(editorReducer(missingState, { type: "start", action: "publish" }, modelCatalogFixture).pending).toBeUndefined();
  const fixed = transferPhoneBase();
  const specialist = fixed.participants.specialist!;
  if (specialist.type !== "human") throw new Error("expected human");
  specialist.connection.caller_id = { type: "number", number: "+15550003000" } as never;
  const fixedDoc = parseSource(JSON.stringify(fixed));
  const fixedState = createEditorState({ document: fixedDoc });
  expect(fixedState.clientIssues.filter((i) => i.path.join(".").includes("caller_id"))).toEqual([]);
  expect(editorReducer(fixedState, { type: "start", action: "publish" }, modelCatalogFixture).pending).toBeDefined();
});

test("malformed caller-ID objects cannot be saved as editable number issues", () => {
  for (const value of [null, 10, {type: "other"}, {type: "number"}, {type: "incoming_number", number: "+15550002000"}]) {
    const flowDefinition = transferPhoneBase();
    const staff = flowDefinition.participants.specialist!;
    if (staff.type !== "human") throw new Error("expected staff");
    Object.assign(staff.connection, {caller_id: value});
    const errors = validateSource(flowDefinition).filter((issue) => issue.path.includes("caller_id"));
    expect(errors.length).toBeGreaterThan(0);
    expect(errors.every(issue => !issue.code?.startsWith("caller_id_"))).toBe(true);
  }
});

test("incoming_number needs same tenant service; explicit works with web caller", () => {
  const different = transferPhoneBase();
  different.participants.caller = {
    type: "human",
    connection: { service: "twilio", mode: "receive", admission: "start_call", number: "+15550001000" },
  };
  const specialist = different.participants.specialist!;
  if (specialist.type !== "human") throw new Error("expected human");
  specialist.connection.caller_id = { type: "incoming_number" } as never;
  expect(validateSource(different)).toContainEqual(
    expect.objectContaining({ code: "caller_id_incoming_unavailable", path: ["participants", "specialist", "connection", "caller_id"] }),
  );
  const webExplicit = transferPhoneBase();
  webExplicit.participants.caller = { type: "human", connection: { service: "web", mode: "receive", admission: "start_call" } };
  const webSpecialist = webExplicit.participants.specialist!;
  if (webSpecialist.type !== "human") throw new Error("expected human");
  webSpecialist.connection.caller_id = { type: "number", number: "+15550003000" } as never;
  expect(validateSource(webExplicit).filter((i) => JSON.stringify(i.path) === JSON.stringify(["participants", "specialist", "connection", "caller_id"]))).toEqual([]);
});
