import { cleanup, fireEvent, render, screen, within } from "@testing-library/react";
import { afterEach, expect, test } from "vitest";
import { SipReview } from "./SipReview";

afterEach(cleanup);

test("add an existing SIP account without storing a password in the account list", () => {
  render(<SipReview page="integrations" />);
  fireEvent.click(screen.getByRole("button", { name: "Connect SIP" }));
  const form = within(screen.getByRole("dialog", { name: "Connect SIP" }));
  for (const [label, value] of [
    ["Connection name", "Returns"],
    ["SIP server", "pbx.example.test"],
    ["SIP username", "returns"],
    ["Password", "placeholder"],
    ["Extension", "0042"],
  ] as const) {
    fireEvent.change(form.getByLabelText(label, { exact: false }), { target: { value } });
  }
  fireEvent.click(form.getByRole("button", { name: "Connect SIP" }));
  expect(screen.queryByRole("dialog")).toBeNull();
  expect(screen.getByText("Returns")).toBeVisible();
  expect(screen.getByText(/0042/)).toBeVisible();
  expect(document.body.textContent).not.toContain("placeholder");
});

test("incoming account can change without offering outgoing flow creation", () => {
  render(<SipReview page="incoming" />);
  expect(screen.queryByText(/Preview outgoing flow/)).toBeNull();
  expect(screen.getByLabelText("Participant name")).toBeVisible();
  expect(screen.getByRole("tab", { name: "Models" })).toBeVisible();
  const picker = screen.getByRole("combobox", { name: "Incoming connection" });
  fireEvent.keyDown(picker, { key: "Enter" });
  for (const name of [/WebRTC/, /Telnyx/, /Asterisk.*Library/]) {
    expect(screen.getByRole("option", { name })).toBeVisible();
  }
  fireEvent.click(screen.getByRole("option", { name: /Asterisk.*Reception/ }));
  expect(picker).toHaveTextContent("2002");
  expect(screen.queryByText(/must be an E.164/)).toBeNull();
  expect(screen.queryByRole("button", { name: /[1-9] issues?/ })).toBeNull();
});

test("caller or destination is remote and the second line identifies the local SIP account", () => {
  render(<SipReview page="calls" />);
  expect(screen.getAllByText("To Library · 2001")).toHaveLength(2);
  expect(screen.getByText("From Library · 2001")).toBeVisible();
  expect(screen.getAllByText("1001")).toHaveLength(2);
});

test("SIP and MCP share the same button style and open matching dialogs", () => {
  render(<SipReview page="integrations" />);
  const sip = screen.getByRole("button", { name: "Connect SIP" });
  const mcp = screen.getByRole("button", { name: "Connect MCP" });
  expect(sip.className).toBe(mcp.className);
  fireEvent.click(mcp);
  expect(screen.getByRole("dialog", { name: "Connect MCP" })).toBeVisible();
});

test("the account list doesn't imply that each SIP account owns two flows", () => {
  render(<SipReview page="integrations" />);
  expect(screen.queryAllByRole("button", { name: /Incoming flow|Outgoing flow/ })).toHaveLength(0);
  expect(screen.getAllByRole("button", { name: "Manage" })).toHaveLength(2);
});

test("Manage previews saved SIP details until Edit and discards cancelled edits", () => {
  render(<SipReview page="integrations" />);
  fireEvent.click(screen.getAllByRole("button", { name: "Manage" })[0]!);
  const dialog = within(screen.getByRole("dialog"));
  for (const value of ["Library", "pbx.example.test", "5061", "library-desk", "2001", "••••••••••••"]) {
    expect(dialog.getByText(value)).toBeVisible();
  }
  expect(dialog.queryByRole("textbox")).toBeNull();
  expect(dialog.queryByLabelText("Password")).toBeNull();
  fireEvent.click(dialog.getByRole("button", { name: "Edit credentials" }));
  expect(dialog.getByLabelText("Password")).toHaveValue("");
  fireEvent.change(dialog.getByLabelText("Connection name"), { target: { value: "Cancelled" } });
  fireEvent.change(dialog.getByLabelText("Password"), { target: { value: "sample" } });
  fireEvent.click(dialog.getByText("Cancel"));
  expect(dialog.getByText("Library")).toBeVisible();
  fireEvent.click(dialog.getByRole("button", { name: "Edit credentials" }));
  expect(dialog.getByLabelText("Connection name")).toHaveValue("Library");
  expect(dialog.getByLabelText("Password")).toHaveValue("");
  fireEvent.change(dialog.getByLabelText("Connection name"), { target: { value: "Loans" } });
  fireEvent.click(dialog.getByText("Save changes"));
  fireEvent.click(screen.getAllByRole("button", { name: "Manage" })[0]!);
  expect(within(screen.getByRole("dialog")).getByText("Loans")).toBeVisible();
});

test("SIP rows open Call Details with an Audio Quality tab", () => {
  render(<SipReview page="calls" />);
  fireEvent.click(screen.getAllByText("1001")[0]!);
  expect(screen.getByRole("heading", { name: "Call details" })).toBeInTheDocument();
  expect(screen.queryByText("Packet loss")).toBeNull();
  fireEvent.click(screen.getByRole("button", { name: "Audio Quality" }));
  expect(screen.getByText("Packet loss")).toBeVisible();
  expect(screen.queryByRole("dialog")).toBeNull();
});

test("search the incoming picker by extension", () => {
  render(<SipReview page="incoming" />);
  fireEvent.keyDown(screen.getByRole("combobox", { name: "Incoming connection" }), { key: "Enter" });
  fireEvent.change(screen.getByPlaceholderText("Search connections…"), { target: { value: "2002" } });
  expect(screen.getAllByRole("option")).toHaveLength(1);
  expect(screen.getByRole("option", { name: /Reception/ })).toBeVisible();
});

test("Telnyx opens Phone connection and only replaces the account after assignment", async () => {
  render(<SipReview page="incoming" />);
  const picker = screen.getByRole("combobox", { name: "Incoming connection" });
  function openTelnyx() {
    fireEvent.keyDown(picker, { key: "Enter" });
    fireEvent.click(screen.getByRole("option", { name: /Telnyx/ }));
    return within(screen.getByRole("dialog", { name: "Telnyx phone connection" }));
  }
  fireEvent.click(openTelnyx().getByRole("button", { name: "Cancel" }));
  expect(picker).toHaveTextContent("Library");
  const modal = openTelnyx();
  expect(modal.queryByLabelText("Telephony service")).toBeNull();
  expect(modal.getByLabelText("Connection type")).toBeVisible();
  fireEvent.click(await modal.findByRole("radio", { name: /Appointments/ }));
  fireEvent.click(modal.getByRole("button", { name: "Assign number" }));
  expect(picker).toHaveTextContent("+15550003000");
  expect(await openTelnyx().findByRole("radio", { name: /Appointments/ })).toBeChecked();
});

test("disconnected Twilio remains searchable but cannot open a phone dialog", () => {
  render(<SipReview page="incoming" />);
  fireEvent.click(screen.getByRole("combobox", { name: "Incoming connection" }));
  fireEvent.change(screen.getByPlaceholderText("Search connections…"), { target: { value: "twilio" } });
  const option = screen.getByRole("option", { name: /Twilio.*Not connected/ });
  expect(option).toHaveAttribute("aria-disabled", "true");
  fireEvent.click(option);
  expect(screen.queryByRole("dialog", { name: /phone connection/i })).toBeNull();
});

test("connected Twilio opens number selection without a second provider choice", async () => {
  render(<SipReview page="incoming" twilioConnected />);
  const picker = screen.getByRole("combobox", { name: "Incoming connection" });
  fireEvent.click(picker);
  fireEvent.click(screen.getByRole("option", { name: /Twilio/ }));
  const modal = within(screen.getByRole("dialog", { name: "Twilio phone connection" }));
  expect(modal.queryByRole("combobox", { name: "Call from" })).toBeNull();
  expect(modal.queryByLabelText("Telephony service")).toBeNull();
  expect(modal.queryByLabelText("Connection type")).toBeNull();
  fireEvent.click(await modal.findByRole("radio", { name: /Circulation/ }));
  fireEvent.click(modal.getByRole("button", { name: "Assign number" }));
  expect(picker).toHaveTextContent("Twilio");
  expect(picker).toHaveTextContent("+12025550144");
  fireEvent.click(picker);
  fireEvent.click(screen.getByRole("option", { name: /Telnyx/ }));
  expect(await screen.findByRole("radio", { name: /Appointments/ })).not.toBeChecked();
  expect(screen.getByRole("button", { name: "Assign number" })).toBeDisabled();
});

test("Add human uses the searchable picker and defaults caller ID to the same service's incoming number", async () => {
  render(<SipReview page="incoming" />);
  fireEvent.click(screen.getByRole("combobox", { name: "Incoming connection" }));
  fireEvent.click(screen.getByRole("option", { name: /Telnyx/ }));
  fireEvent.click(await screen.findByRole("radio", { name: /Appointments/ }));
  fireEvent.click(screen.getByRole("button", { name: "Assign number" }));
  fireEvent.click(screen.getByRole("button", { name: "Add human" }));
  fireEvent.click(await screen.findByRole("combobox", { name: "Transfer connection" }));
  expect(screen.getByRole("option", { name: /Twilio/ })).toHaveAttribute("aria-disabled", "true");
  fireEvent.click(screen.getByRole("option", { name: /Telnyx/ }));
  const modal = within(screen.getByRole("dialog", { name: "Telnyx phone connection" }));
  expect(modal.queryByLabelText("Telephony service")).toBeNull();
  expect(modal.getByLabelText("Call from")).toHaveTextContent("+15550003000");
  fireEvent.click(modal.getByRole("button", { name: "Use service" }));
  expect(screen.queryByLabelText("Call from")).toBeNull();
  expect(screen.getByRole("combobox", { name: "Transfer connection" })).toHaveTextContent("Caller ID");
  expect(screen.getByRole("combobox", { name: "Transfer connection" })).toHaveTextContent("+15550003000");
  expect(screen.getByRole("textbox", { name: /Phone number/ })).toHaveValue("");
});

test("a transfer on another provider needs a caller ID from its inventory", async () => {
  render(<SipReview page="incoming" twilioConnected />);
  fireEvent.click(screen.getByRole("button", { name: "Add human" }));
  fireEvent.click(await screen.findByRole("combobox", { name: "Transfer connection" }));
  fireEvent.click(screen.getByRole("option", { name: /Twilio/ }));
  const modal = within(screen.getByRole("dialog", { name: "Twilio phone connection" }));
  expect(modal.queryByRole("combobox", { name: "Call from" })).toBeNull();
  expect(modal.getByRole("button", { name: "Use service" })).toBeDisabled();
  fireEvent.click(await modal.findByRole("radio", { name: /Circulation/ }));
  fireEvent.click(modal.getByRole("button", { name: "Use service" }));
  expect(screen.getByRole("combobox", { name: "Transfer connection" })).toHaveTextContent("+12025550144");
  expect(screen.getByRole("textbox", { name: /Phone number/ })).toHaveValue("");
});

test("choosing another caller ID in the modal preserves the human destination", async () => {
  render(<SipReview page="incoming" telnyxEntry />);
  fireEvent.click(screen.getByRole("button", { name: "Add human" }));
  const picker = await screen.findByRole("combobox", { name: "Transfer connection" });
  function open() {
    fireEvent.click(picker);
    fireEvent.click(screen.getByRole("option", { name: /Telnyx/ }));
  }
  open();
  fireEvent.click(screen.getByRole("button", { name: "Use service" }));
  const destination = screen.getByRole("textbox", { name: /Phone number/ });
  fireEvent.change(destination, { target: { value: "+12025550183" } });
  fireEvent.blur(destination);
  open();
  fireEvent.keyDown(screen.getByLabelText("Call from"), { key: "Enter" });
  fireEvent.click(await screen.findByRole("option", { name: "Another number" }));
  fireEvent.click(await screen.findByRole("radio", { name: /Appointments/ }));
  fireEvent.click(screen.getByRole("button", { name: "Use service" }));
  expect(picker).toHaveTextContent("+15550003000");
  expect(screen.getByRole("textbox", { name: /Phone number/ })).toHaveValue("+12025550183");
});

test("SIP destination extension survives switching participant tabs", async () => {
  render(<SipReview page="incoming" />);
  fireEvent.click(screen.getByRole("button", { name: "Add human" }));
  fireEvent.click(await screen.findByRole("combobox", { name: "Transfer connection" }));
  fireEvent.click(screen.getByRole("option", { name: /Asterisk.*Reception/ }));
  fireEvent.change(screen.getByLabelText("Destination extension"), { target: { value: "0101" } });
  fireEvent.mouseDown(screen.getByRole("tab", { name: "Data" }), { button: 0 });
  fireEvent.mouseDown(screen.getByRole("tab", { name: "Connection" }), { button: 0 });
  expect(screen.getByLabelText("Destination extension")).toHaveValue("0101");
});

test("the human inspector explains routing and the connected story can publish", async () => {
  const { container } = render(<SipReview page="incoming" telnyxEntry />);
  fireEvent.click(screen.getByRole("button", { name: "Add human" }));
  expect(await screen.findByText(/Librarian → Transfers/)).toBeVisible();
  fireEvent.click(container.querySelector('[data-id="intake"]')!);
  fireEvent.mouseDown(await screen.findByRole("tab", { name: "Transfers" }), { button: 0 });
  fireEvent.click(screen.getByRole("button", { name: "Add destination" }));
  fireEvent.click(await screen.findByRole("button", { name: "Add Human" }));
  fireEvent.click(screen.getByRole("button", { name: "Publish" }));
  expect((await screen.findAllByText(/Published/))[0]).toBeVisible();
});
