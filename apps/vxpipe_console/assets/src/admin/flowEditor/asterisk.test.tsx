import { useState } from "react";
import { cleanup, fireEvent, render, screen } from "@testing-library/react";
import { afterEach, expect, test, vi } from "vitest";
import { FlowLevelInspector } from "./flow-level-inspector";
import { HumanInspector } from "./human-inspector";
import { editorFixture } from "./editorFixtures";
import { modelCatalogFixture } from "../modelCatalogFixtures";
import { validateSource } from "./validation";
import { storyPhoneNumbers, storyTelnyx, storyTwilio } from "./phone-number-fixtures";
afterEach(cleanup);
const id = "d0c10000-1234-4321-8000-098765432100";
const service = "asterisk_" + id;
const lookups = {
  telephonyServices: [storyTelnyx],
  phoneNumbers: storyPhoneNumbers,
  credentialNames: {},
  mcpIntegrations: [],
  asteriskAccounts: [{ id, service, name: "Library", extension: "2001" }],
};
test("loading Asterisk accounts only updates the options in an open connection picker", () => {
  const props = { document: editorFixture, catalog: modelCatalogFixture, onChange: vi.fn() };
  const renderInspector = (accounts?: typeof lookups.asteriskAccounts) => (
    <FlowLevelInspector {...props} lookups={{ ...lookups, asteriskAccounts: accounts }} />
  );
  const { rerender } = render(renderInspector());
  const picker = screen.getByRole("combobox", { name: "Incoming connection" });
  fireEvent.click(picker);
  const input = screen.getByPlaceholderText("Search connections…");
  fireEvent.change(input, { target: { value: "Library" } });
  rerender(renderInspector([]));
  expect(screen.queryByRole("option", { name: /Library/ })).toBeNull();
  rerender(renderInspector(lookups.asteriskAccounts));
  expect(input).toHaveValue("Library");
  expect(screen.getByRole("option", { name: /Library/ })).toBeVisible();
  expect(picker).toHaveTextContent("WebRTC");
  expect(props.onChange).not.toHaveBeenCalled();
});

test.each([undefined, "+12025550144"])("outgoing carrier changes preserve the destination (%s) and skip caller ID", async number => {
  const document = structuredClone(editorFixture);
  delete document.flowDefinition.incoming_call;
  document.flowDefinition.outgoing_call = { callee: "caller", handled_by: "intake" };
  const destination = number ? { number } : {};
  document.flowDefinition.participants.caller = {
    type: "human",
    connection: { service: "twilio", mode: "dial", ...destination },
  };
  const phoneNumbers = vi.fn(storyPhoneNumbers);
  const onChange = vi.fn();
  render(<FlowLevelInspector document={document} onChange={onChange} catalog={modelCatalogFixture}
    lookups={{ ...lookups, telephonyServices: [storyTelnyx, storyTwilio], phoneNumbers }} />);
  const picker = screen.getByRole("combobox", { name: "Outgoing connection" });
  expect(picker).toHaveTextContent("Twilio");
  expect(picker).not.toHaveTextContent("Number from request");
  expect(screen.queryByText(/transfers here/i)).toBeNull();
  fireEvent.click(picker);
  expect(screen.queryByRole("option", { name: /WebRTC|Asterisk/ })).toBeNull();
  fireEvent.click(screen.getByRole("option", { name: /Telnyx/ }));
  expect(screen.queryByLabelText("Call from")).toBeNull();
  expect(screen.queryByLabelText("Telephony service")).toBeNull();
  fireEvent.click(screen.getByRole("button", { name: "Cancel" }));
  expect(onChange).not.toHaveBeenCalled();
  fireEvent.click(picker);
  fireEvent.click(screen.getByRole("option", { name: /Telnyx/ }));
  fireEvent.keyDown(screen.getByRole("combobox", { name: "Connection type" }), { key: "ArrowDown" });
  fireEvent.click(await screen.findByRole("option", { name: "SIP: demoSupport" }));
  fireEvent.click(screen.getByRole("button", { name: "Use service" }));
  expect(onChange.mock.lastCall?.[0].flowDefinition.participants.caller.connection).toEqual({
    service: "support", sip_credential_id: storyTelnyx.sip_credentials[0]!.id,
    mode: "dial", admission: "start_call", ...destination,
  });
  expect(phoneNumbers).not.toHaveBeenCalled();
});

test("outgoing changes show the transport and clear a previous SIP login when choosing Twilio", () => {
  const document = structuredClone(editorFixture);
  delete document.flowDefinition.incoming_call;
  document.flowDefinition.outgoing_call = { callee: "caller", handled_by: "intake" };
  const login = storyTelnyx.sip_credentials[0]!;
  document.flowDefinition.participants.caller = {
    type: "human",
    connection: { service: login.service, mode: "dial", sip_credential_id: login.id },
  };
  const onChange = vi.fn();
  render(<FlowLevelInspector document={document} onChange={onChange} catalog={modelCatalogFixture}
    lookups={{ ...lookups, telephonyServices: [storyTelnyx, storyTwilio] }} />);
  const picker = screen.getByRole("combobox", { name: "Outgoing connection" });
  expect(picker).toHaveTextContent("SIP · demoSupport");
  fireEvent.click(picker);
  fireEvent.click(screen.getByRole("option", { name: /Twilio/ }));
  expect(onChange.mock.lastCall?.[0].flowDefinition.participants.caller.connection).toStrictEqual({
    service: "twilio", mode: "dial", admission: "start_call",
  });
});

function Editor({ entry }: { entry: boolean }) {
  const [document, onChange] = useState(structuredClone(editorFixture));
  const props = {
    issues: [
      {
        code: "conflict",
        path: ["participants", entry ? "caller" : "specialist", "connection"],
        reason: "Connection conflict",
      },
    ],
    document,
    onChange,
    lookups,
    catalog: modelCatalogFixture,
  };
  return (
    <>
      {entry ? (
        <FlowLevelInspector {...props} />
      ) : (
        <HumanInspector {...props} participantKey="specialist" onRenamed={() => {}} />
      )}
      <output data-testid="source">{JSON.stringify(document.flowDefinition)}</output>
    </>
  );
}
test.each([true, false])(
  "stores SIP identity with a PBX extension only for transfers (entry %s)",
  async (entry) => {
    render(<Editor entry={entry} />);
    fireEvent.click(
      screen.getByRole("combobox", { name: entry ? "Incoming connection" : "Transfer connection" }),
    );
    expect(await screen.findByRole("option", { name: /Twilio/ })).toHaveAttribute("aria-disabled", "true");
    fireEvent.click(screen.getByRole("option", { name: /Library/ }));
    if (!entry)
      fireEvent.change(screen.getByLabelText("Destination extension"), { target: { value: "1002" } });
    expect(screen.getByText("Connection conflict").closest("[data-field-path]")).toHaveAttribute(
      "data-field-path",
      JSON.stringify(["participants", entry ? "caller" : "specialist", "connection"]),
    );
    const flowDefinition = JSON.parse(screen.getByTestId("source").textContent!);
    const key = entry ? "caller" : "specialist";
    expect(flowDefinition.participants[key].connection).toEqual({
      service,
      connection_type: "sip",
      sip_credential_id: id,
      ...(entry
        ? { mode: "receive", admission: "start_call" }
        : { mode: "dial", admission: "transfer", number: "1002" }),
    });
    expect(
      validateSource(flowDefinition).filter((issue) => issue.path.includes("connection") && issue.path.includes(key)),
    ).toEqual([]);
    flowDefinition.participants[key].connection.number = "+14155550111";
    expect(
      validateSource(flowDefinition).some((issue) => issue.path.includes("connection") && issue.path.includes(key)),
    ).toBe(true);
  },
);
test("keeps a custom carrier key beginning with asterisk", () => {
  const flowDefinition = structuredClone(editorFixture.flowDefinition);
  const caller = flowDefinition.participants.caller!;
  if (caller.type !== "human") throw new Error("expected caller");
  caller.connection = {
    service: "asterisk_support",
    mode: "receive",
    admission: "start_call",
    number: "+14155550111",
  };
  expect(
    validateSource(flowDefinition).filter(
      (issue) => issue.path.includes("connection") && issue.path.includes("caller"),
    ),
  ).toEqual([]);
});

test("explains an unavailable saved SIP account without displaying its ID", () => {
  const view = render(<Editor entry />);
  fireEvent.click(screen.getByRole("combobox", { name: "Incoming connection" }));
  fireEvent.click(screen.getByRole("option", { name: /Library/ }));
  const saved = lookups.asteriskAccounts;
  try {
    lookups.asteriskAccounts = [];
    view.rerender(<Editor entry />);
    expect(screen.getByRole("combobox", { name: "Incoming connection" })).toHaveTextContent(
      "SIP account unavailable",
    );
  } finally {
    lookups.asteriskAccounts = saved;
  }
});
