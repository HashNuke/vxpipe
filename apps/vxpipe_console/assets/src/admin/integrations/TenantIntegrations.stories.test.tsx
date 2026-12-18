import { cleanup, fireEvent, render, screen, within } from "@testing-library/react";
import { afterEach, expect, test } from "vitest";
import meta, { Connected, InheritedNative } from "./TenantIntegrations.stories";

afterEach(cleanup);

test("switching tenant categories keeps custom tools on the connected page", async () => {
  render(<meta.component {...Connected.args} />);
  await screen.findByRole("article", { name: "Fixture tools" });
  for (const [label, provider] of [["AI models", "Google AI Studio"], ["Telephony", "Telnyx"]]) {
    fireEvent.click(screen.getByRole("link", { name: label }));
    await screen.findByRole("article", { name: provider });
    expect(screen.queryByRole("article", { name: "Fixture tools" })).toBeNull();
  }
  fireEvent.click(screen.getByRole("link", { name: "Connected integrations" }));
  expect(await screen.findByRole("article", { name: "Fixture tools" })).toBeVisible();
});

test("inherited providers are scoped to their category", async () => {
  render(<meta.component {...InheritedNative.args} />);
  await screen.findByRole("article", { name: "Google AI Studio" });
  fireEvent.click(screen.getByRole("link", { name: "Telephony" }));
  await screen.findByRole("article", { name: "Telnyx" });
  expect(screen.queryByRole("article", { name: "Google AI Studio" })).toBeNull();
});

test("the refreshed category remains available when browsing", async () => {
  render(<meta.component />);
  fireEvent.click(await screen.findByRole("button", { name: "Refresh categories" }));
  fireEvent.click(await screen.findByRole("link", { name: /Calendar/ }));
  await screen.findByRole("heading", { name: "Calendar" });
  expect(screen.getByRole("link", { name: /Calendar/ })).toBeVisible();
});

test("SIP admission creates a separate account without a custom MCP", async () => {
  render(<meta.component {...InheritedNative.args} />);
  expect(await screen.findByRole("button", { name: "Connect MCP" })).toBeVisible();
  fireEvent.click(screen.getByRole("button", { name: "Connect SIP" }));
  const form = within(screen.getByRole("dialog"));
  for (const [label, value] of Object.entries({
    "Connection name": "Returns", "SIP server": "pbx.example.test", "SIP username": "desk",
    Password: "sample-input", Extension: "0042",
  })) fireEvent.change(form.getByLabelText(label, { exact: false }), { target: { value } });
  fireEvent.click(form.getByRole("button", { name: "Connect SIP" }));
  expect(await screen.findByRole("button", { name: "Remove Returns" })).toBeVisible();
  expect(screen.queryByRole("article", { name: "Fixture tools" })).toBeNull();
});
