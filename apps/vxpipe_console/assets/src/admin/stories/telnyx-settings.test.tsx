import { cleanup, fireEvent, render, screen } from "@testing-library/react";
import { afterEach, expect, test } from "vitest";
import settings, { TelnyxCredentials, TelnyxInheritedCredentials, TelnyxSipAdd, TelnyxSipEmpty } from "./integrations/TenantServices.stories";

afterEach(cleanup);

test("SIP stories enter through General and use the production add dialog", async () => {
  render(<settings.component {...settings.args} {...TelnyxSipAdd.args} />);
  fireEvent.click(await screen.findByRole("button", { name: "Edit Telnyx" }));
  expect(await screen.findByRole("tab", { name: "General" })).toHaveAttribute("aria-selected", "true");
  fireEvent.mouseDown(screen.getByRole("tab", { name: "SIP credentials" }), { button: 0 });
  expect(screen.getByRole("button", { name: "Remove demoSupport" })).toBeDisabled();
  fireEvent.click(screen.getByRole("button", { name: "Add credentials" }));
  expect(screen.getByText("Vxpipe verifies this login with Telnyx and stores the password encrypted.")).toBeVisible();
});

test("the empty SIP fixture leaves saved logins out", async () => {
  render(<settings.component {...settings.args} {...TelnyxSipEmpty.args} />);
  fireEvent.click(await screen.findByRole("button", { name: "Edit Telnyx" }));
  fireEvent.mouseDown(await screen.findByRole("tab", { name: "SIP credentials" }), { button: 0 });
  expect(screen.getByText(/No SIP logins yet/)).toBeVisible();
});

test.each([TelnyxCredentials.args, TelnyxInheritedCredentials.args])(
  "SIP settings require a tenant-owned key for $scenario", async (args) => {
    render(<settings.component {...settings.args} {...args} />);
    fireEvent.click(await screen.findByRole("button", { name: args?.scenario === "telnyx-credentials" ? "Connect Telnyx" : "Edit Telnyx" }));
    fireEvent.mouseDown(await screen.findByRole("tab", { name: "SIP credentials" }), { button: 0 });
    expect(screen.getByText(/Save this tenant’s own Telnyx API key/)).toBeVisible();
    expect(screen.queryByRole("button", { name: "Add credentials" })).toBeNull();
    expect(screen.queryByText("demoSupport")).toBeNull();
  },
);
