import { useState } from "react";
import { act, cleanup, fireEvent, render, screen, waitFor } from "@testing-library/react";
import { afterEach, expect, test, vi } from "vitest";
import { PhoneConnectionDialog } from "./phone-connection-dialog";
import { manyStoryPhoneNumbers, storyTelnyx } from "./phone-number-fixtures";
import { ConnectionPicker } from "./connection-picker";
import { editorFixture } from "./editorFixtures";
import type { PhoneNumberLoader } from "./inspectorTypes";
afterEach(cleanup);
function Harness({ configured = true, loader }: { configured?: boolean; loader?: PhoneNumberLoader }) {
  const [document, onChange] = useState(structuredClone(editorFixture));
  return <><ConnectionPicker document={document} onChange={onChange} participantKey="caller" services={configured ? [{ key: "office", name: "Office", provider: "telnyx", sip_credentials: [{ id: "11111111-1234-4321-8000-098765432100", username: "demoSupport", service: "support" }] }] : []} loadNumbers={loader} /><output>{JSON.stringify(document.flowDefinition.participants.caller)}</output></>;
}
test("unconfigured carriers remain disabled in the dropdown and preserve WebRTC", () => {
  render(<Harness configured={false} />);
  const picker = screen.getByRole("combobox", { name: "Incoming connection" });
  fireEvent.click(picker);
  for (const name of [/Twilio/, /Telnyx/]) {
    expect(screen.getByRole("option", { name })).toHaveAttribute("aria-disabled", "true");
  }
  expect(picker).toHaveTextContent("WebRTC");
  expect(screen.queryByRole("dialog", { name: /phone connection/i })).toBeNull();
});
test("owned numbers are fetched, assigned numbers disabled, search and more pages call the server", async () => {
  const loader = vi.fn<PhoneNumberLoader>().mockResolvedValueOnce({ numbers: [
    { id: "1", number: "+15550000001", name: "Support", available: false, assignedTo: ["Published reception"] },
    { id: "2", number: "+15550000002", name: "Office", available: true, assignedTo: [] }
  ], nextPage: "2" }).mockResolvedValue({ numbers: [{ id: "3", number: "+15550000003", name: "New", available: true, assignedTo: [] }], nextPage: null });
  render(<Harness loader={loader} />);
  await choose("Incoming connection", /Telnyx/);
  expect(await screen.findByRole("radio", { name: /Support/ })).toBeDisabled();
  expect(screen.getByText("In use")).toBeInTheDocument();
  expect(screen.queryByText(/Published reception/)).not.toBeInTheDocument();
  expect(screen.queryByRole("combobox", { name: "Telephony service" })).toBeNull();
  expect(screen.getByRole("dialog", { name: "Office phone connection" })).toBeInTheDocument();
  fireEvent.click(screen.getByRole("button", { name: "Load more" }));
  await screen.findByRole("radio", { name: /New/ });
  expect(loader.mock.calls[1]?.slice(0, 3)).toEqual(["office", "", "2"]);
  fireEvent.change(screen.getByRole("textbox", { name: "Search phone numbers" }), { target: { value: "555" } });
  fireEvent.click(screen.getByRole("button", { name: "Search" }));
  await waitFor(() => expect(loader.mock.calls.at(-1)?.slice(0, 3)).toEqual(["office", "555", null]));
  fireEvent.click(await screen.findByRole("radio", { name: /New/ }));
  fireEvent.click(screen.getByRole("button", { name: "Assign number" }));
  expect(screen.getByRole("status").textContent).toContain('"number":"+15550000003"');
  expect(screen.queryByRole("dialog")).not.toBeInTheDocument();
  expect(screen.getByRole("combobox", { name: "Incoming connection" })).toHaveTextContent("+15550000003");
  await choose("Incoming connection", /WebRTC/);
  expect(screen.getByText("WebRTC")).toBeInTheDocument();
  expect(screen.queryByText("+15550000003")).toBeNull();
  expect(screen.getByRole("status").textContent).not.toContain('"number"');
});

test("connection-level errors remain visible alongside the picker", () => {
  render(<ConnectionPicker document={editorFixture} onChange={vi.fn()} participantKey="caller" services={[]} issues={[{ code: "invalid_flow", path: ["participants", "caller", "connection"], reason: "Choose a working connection" }]} />);
  expect(screen.getByText("Choose a working connection")).toBeInTheDocument();
});

test.each([
  { numbers: [], message: "Please buy a phone number on the telephony platform." },
  { numbers: [{ id: "used", number: "+15550000001", name: "Support", available: false, assignedTo: ["Support desk"] }], message: "No phone numbers available for use. Please buy a phone number on the telephony platform" }
])("phone inventory guidance: $message", async ({ numbers, message }) => {
  render(<Harness loader={vi.fn<PhoneNumberLoader>().mockResolvedValue({ numbers, nextPage: null })} />);
  await choose("Incoming connection", /Telnyx/);
  expect(await screen.findByText(message)).toBeInTheDocument();
  expect(screen.queryByText(/Existing voice numbers connected/)).not.toBeInTheDocument();
  expect(screen.getByRole("button", { name: "Assign number" })).toBeDisabled();
});

async function choose(label: string, option: string | RegExp) {
  fireEvent.keyDown(screen.getByRole("combobox", { name: label }), { key: "ArrowDown" });
  fireEvent.click(await screen.findByRole("option", { name: option }));
}

test("SIP reloads numbers for the chosen login and persists only its reference until switching back", async () => {
  const loader = vi.fn<PhoneNumberLoader>().mockImplementation(async service => ({
    numbers: [{ id: "1", number: "+15550000001", name: service, available: true, assignedTo: [] }], nextPage: null,
  }));
  render(<Harness loader={loader} />);
  await choose("Incoming connection", /Telnyx/);
  fireEvent.click(await screen.findByRole("radio", { name: /office/ }));
  expect(screen.getByRole("combobox", { name: "Connection type" })).toHaveTextContent("WebSocket");
  expect(screen.queryByRole("combobox", { name: "SIP credentials" })).toBeNull();
  await choose("Connection type", "SIP: demoSupport");
  expect(await screen.findByRole("radio", { name: /support/ })).toBeChecked();
  expect(screen.queryByRole("radio", { name: /office/ })).toBeNull();
  fireEvent.click(screen.getByRole("button", { name: "Assign number" }));
  expect(JSON.parse(screen.getByRole("status").textContent!).connection).toEqual({
    service: "support", mode: "receive", admission: "start_call", number: "+15550000001", sip_credential_id: "11111111-1234-4321-8000-098765432100",
  });
  await choose("Incoming connection", /Telnyx/);
  expect(screen.getByRole("combobox", { name: "Connection type" })).toHaveTextContent("SIP: demoSupport");
  await choose("Connection type", "WebSocket");
  expect(await screen.findByRole("radio", { name: /office/ })).toBeChecked();
  fireEvent.click(screen.getByRole("button", { name: "Assign number" }));
  expect(JSON.parse(screen.getByRole("status").textContent!).connection).toEqual({
    service: "office", mode: "receive", admission: "start_call", number: "+15550000001",
  });
});

test("a missing login on an outgoing callee cannot silently switch to Call Control", async () => {
  const document = structuredClone(editorFixture);
  delete document.flowDefinition.incoming_call;
  document.flowDefinition.outgoing_call = { callee: "caller", handled_by: "intake" };
  document.flowDefinition.participants.caller = { type: "human", connection: {
    service: "removed", mode: "dial", sip_credential_id: "11111111-1234-4321-8000-098765432100",
  } };
  render(<ConnectionPicker document={document} onChange={vi.fn()} participantKey="caller" services={[{ key: "telnyx", name: "Telnyx", provider: "telnyx" }]} />);
  await choose("Outgoing connection", /Telnyx/);
  expect(screen.getByRole("combobox", { name: "Connection type" })).toHaveTextContent("SIP");
  expect(screen.getByRole("alert")).toHaveTextContent("unavailable");
  expect(screen.getByRole("button", { name: "Use service" })).toBeDisabled();
});

test("switching SIP logins keeps a later-page caller ID and validates it against the new service", async () => {
  const onSelect = vi.fn();
  const loader = vi.fn(manyStoryPhoneNumbers);
  render(<PhoneConnectionDialog services={[storyTelnyx]} currentService="support" currentLogin={storyTelnyx.sip_credentials[0]!.id}
    incoming={false} staffCallerId={{ incomingNumber: () => undefined }} loadNumbers={loader} onCancel={vi.fn()} onSelect={onSelect} />);
  await choose("Call from", "Another number");
  fireEvent.click(await screen.findByRole("button", { name: "Load more" }));
  fireEvent.click(await screen.findByRole("radio", { name: /Parkside Support/ }));
  await choose("Connection type", "SIP: demoSales");
  expect(screen.getByRole("combobox", { name: "Call from" })).toHaveTextContent("Another number");
  expect(await screen.findByRole("radio", { name: /Parkside Support/ })).toBeChecked();
  expect(loader.mock.calls.at(-1)?.slice(0, 3)).toEqual(["sales", "+15550108002", null]);
  fireEvent.click(screen.getByRole("button", { name: "Load more" }));
  await screen.findByRole("radio", { name: /Parkside Billing/ });
  expect(screen.getAllByRole("radio", { name: /Parkside Support/ })).toHaveLength(1);
  fireEvent.click(screen.getByRole("button", { name: "Use service" }));
  expect(onSelect).toHaveBeenCalledWith("sales", "+15550108002", { type: "number", number: "+15550108002" }, storyTelnyx.sip_credentials[1]!.id);
});

test("a pending or unavailable SIP inventory cannot authorize an incoming number, but switching back restores it", async () => {
  const item = { id: "1", number: "+15550000001", name: "Office", available: true, assignedTo: [] };
  let finish!: () => void;
  const loader: PhoneNumberLoader = async service => {
    if (service === "support") await new Promise<void>(resolve => { finish = resolve; });
    return { numbers: [{ ...item, available: service === "office" }], nextPage: null };
  };
  render(<Harness loader={loader} />);
  await choose("Incoming connection", /Telnyx/);
  fireEvent.click(await screen.findByRole("radio", { name: /Office/ }));
  await choose("Connection type", "SIP: demoSupport");
  expect(screen.getByRole("button", { name: "Assign number" })).toBeDisabled();
  finish();
  expect(await screen.findByRole("radio", { name: /Office/ })).not.toBeChecked();
  expect(screen.getByRole("button", { name: "Assign number" })).toBeDisabled();
  await choose("Connection type", "WebSocket");
  expect(await screen.findByRole("radio", { name: /Office/ })).toBeChecked();
});

test("a number missing from the new connection stays visible and cannot be assigned", async () => {
  const loader: PhoneNumberLoader = async service => ({
    numbers: service === "office" ? [{ id: "1", number: "+15550000001", name: "Office", available: true, assignedTo: [] }] : [],
    nextPage: null,
  });
  render(<Harness loader={loader} />);
  await choose("Incoming connection", /Telnyx/);
  fireEvent.click(await screen.findByRole("radio", { name: /Office/ }));
  await choose("Connection type", "SIP: demoSupport");
  expect(await screen.findByText("+15550000001 isn’t available on this connection.")).toBeVisible();
  expect(screen.queryByText(/Please buy/)).not.toBeInTheDocument();
  expect(screen.getByRole("button", { name: "Assign number" })).toBeDisabled();
  await choose("Connection type", "WebSocket");
  expect(await screen.findByRole("radio", { name: /Office/ })).toBeChecked();
});

test("reopening a saved caller ID with an inventory reader requires fresh confirmation", async () => {
  const onSelect = vi.fn();
  const loader = vi.fn<PhoneNumberLoader>().mockResolvedValue({ numbers: [], nextPage: null });
  render(<PhoneConnectionDialog services={[storyTelnyx]} currentService="telnyx" incoming={false}
    staffCallerId={{ current: { type: "number", number: "+15550000001" }, incomingNumber: () => undefined }}
    loadNumbers={loader} onCancel={vi.fn()} onSelect={onSelect} />);
  const submit = screen.getByRole("button", { name: "Use service" });
  expect(submit).toBeDisabled();
  expect(await screen.findByText(/isn’t available on this connection/)).toBeVisible();
  expect(submit).toBeDisabled();
});

test("a late exact lookup cannot authorize a different SIP login", async () => {
  const item = { id: "1", number: "+15550000001", name: "Office", available: true, assignedTo: [] };
  let release!: () => void;
  const pending = new Promise<void>(resolve => { release = resolve; });
  const loader = vi.fn<PhoneNumberLoader>(async (service, search) => {
    if (service === "sales") return { numbers: [], nextPage: null };
    if (service === "support" && !search) return { numbers: [], nextPage: "2" };
    if (service === "support") await pending;
    return { numbers: [item], nextPage: null };
  });
  render(<PhoneConnectionDialog services={[storyTelnyx]} currentService="telnyx" incoming
    loadNumbers={loader} onCancel={vi.fn()} onSelect={vi.fn()} />);
  fireEvent.click(await screen.findByRole("radio", { name: /Office/ }));
  await choose("Connection type", "SIP: demoSupport");
  await waitFor(() => expect(loader).toHaveBeenCalledWith("support", item.number, null, expect.any(AbortSignal)));
  await choose("Connection type", "SIP: demoSales");
  await screen.findByText(/isn’t available on this connection/);
  await act(async () => { release(); });
  expect(screen.queryByRole("radio", { name: /Office/ })).toBeNull();
  expect(screen.getByRole("button", { name: "Assign number" })).toBeDisabled();
});
