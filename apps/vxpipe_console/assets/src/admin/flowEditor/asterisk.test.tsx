import { useState } from "react";
import { cleanup, fireEvent, render, screen } from "@testing-library/react";
import { afterEach, expect, test } from "vitest";
import { FlowLevelInspector } from "./flow-level-inspector";
import { HumanInspector } from "./human-inspector";
import { editorFixture } from "./editorFixtures";
import { modelCatalogFixture } from "../modelCatalogFixtures";
import { validateSource } from "./validation";
import { storyPhoneNumbers, storyTelnyx } from "./phone-number-fixtures";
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
      <output data-testid="source">{JSON.stringify(document.source)}</output>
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
    const source = JSON.parse(screen.getByTestId("source").textContent!);
    const key = entry ? "caller" : "specialist";
    expect(source.participants[key].connection).toEqual({
      service,
      connection_type: "sip",
      sip_credential_id: id,
      ...(entry
        ? { mode: "receive", admission: "start_call" }
        : { mode: "dial", admission: "transfer", number: "1002" }),
    });
    expect(
      validateSource(source).filter((issue) => issue.path.includes("connection") && issue.path.includes(key)),
    ).toEqual([]);
    source.participants[key].connection.number = "+14155550111";
    expect(
      validateSource(source).some((issue) => issue.path.includes("connection") && issue.path.includes(key)),
    ).toBe(true);
  },
);
test("keeps a custom carrier key beginning with asterisk", () => {
  const source = structuredClone(editorFixture.source);
  const caller = source.participants.caller!;
  if (caller.type !== "human") throw new Error("expected caller");
  caller.connection = {
    service: "asterisk_support",
    mode: "receive",
    admission: "start_call",
    number: "+14155550111",
  };
  expect(
    validateSource(source).filter(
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
