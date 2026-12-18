import { cleanup, fireEvent, render, screen, waitFor, within } from "@testing-library/react";
import { afterEach, expect, test, vi } from "vitest";
import { SipReview } from "./SipReview";
import { AccountDirectory } from "./SipProduction.stories";

afterEach(() => {
  cleanup();
  vi.unstubAllGlobals();
});

test("Library and Reception use the Console inventory, permissions and credential dialog", async () => {
  vi.stubGlobal("scrollTo", vi.fn());
  render(<SipReview page="integrations" />);
  const accounts = within(await screen.findByRole("region", { name: "SIP accounts" }));
  expect(accounts.getByRole("button", { name: "Remove Library" })).toBeDisabled();
  expect(accounts.getByRole("button", { name: "Manage Reception" })).toBeVisible();
  fireEvent.click(accounts.getByRole("button", { name: "Manage Library" }));
  fireEvent.click(screen.getByRole("button", { name: "Edit credentials" }));
  expect(screen.getByText(/Use a server approved/)).toBeVisible();
  expect(screen.getByLabelText("Password")).toHaveValue("");
  fireEvent.change(screen.getByLabelText("Connection name"), { target: { value: "Main library" } });
  fireEvent.click(screen.getByRole("button", { name: "Save changes" }));
  expect(await screen.findByRole("button", { name: "Manage Main library" })).toBeVisible();
});

test("the single-account example retains the unapproved server error", async () => {
  vi.stubGlobal("scrollTo", vi.fn());
  render(<AccountDirectory />);
  fireEvent.click(await screen.findByRole("button", { name: "Manage Library" }));
  fireEvent.click(screen.getByRole("button", { name: "Edit credentials" }));
  fireEvent.click(screen.getByRole("button", { name: "Save changes" }));
  expect(await screen.findByRole("alert")).toHaveTextContent(/not been approved/);
});

test("creating and removing a sample account preserves Library and discards the password", async () => {
  vi.stubGlobal("scrollTo", vi.fn());
  vi.stubGlobal("confirm", () => true);
  render(<SipReview page="integrations" />);
  fireEvent.click(await screen.findByRole("button", { name: "Connect SIP" }));
  const form = within(screen.getByRole("dialog"));
  for (const [label, value] of Object.entries({
    "Connection name": "Returns", "SIP server": "pbx.example.test", "SIP username": "desk",
    Password: "sample-input", Extension: "0042",
  })) fireEvent.change(form.getByLabelText(label, { exact: false }), { target: { value } });
  fireEvent.click(form.getByRole("button", { name: "Connect SIP" }));
  const remove = await screen.findByRole("button", { name: "Remove Returns" });
  expect(screen.getByText(/0042/)).toBeVisible();
  expect(document.body).not.toHaveTextContent("sample-input");
  fireEvent.click(remove);
  await waitFor(() => expect(screen.queryByRole("button", { name: "Remove Returns" })).toBeNull());
  expect(screen.getByRole("button", { name: "Remove Library" })).toBeDisabled();
});
