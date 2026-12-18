import agents from "./AgentInspector.stories";
import { cleanup, fireEvent, render, screen, within } from "@testing-library/react";
import { afterEach, expect, test } from "vitest";
import settings from "./FlowLevelInspector.stories";
import human from "./HumanInspectors.stories";

afterEach(cleanup);

test("incoming settings offer the production connection picker without SIP accounts", async () => {
  render(<settings.component {...settings.args} />);
  fireEvent.click(screen.getByRole("combobox", { name: "Incoming connection" }));
  fireEvent.click(await screen.findByRole("option", { name: /Telnyx/ }));
  expect(await screen.findByRole("radio", { name: /Support/ })).toBeDisabled();
});

test("human destinations show the selected transfer caller ID in the picker", () => {
  render(<human.component {...human.args} />);
  expect(screen.getByRole("combobox", { name: "Transfer connection" })).toHaveTextContent("+15550003000");
});

test.each(["agent", "human"])("removing a %s returns to call settings", async kind => {
  render(kind === "agent" ? <agents.component {...agents.args} /> : <human.component {...human.args} />);
  fireEvent.click(screen.getByRole("button", { name: "Delete participant" }));
  const dialog = within(screen.getByRole("dialog"));
  fireEvent.click(dialog.getByRole("button", { name: "Delete participant" }));
  expect(await screen.findByRole("heading", { name: "Call settings" })).toBeVisible();
  expect(screen.getByRole("combobox", { name: "Incoming connection" })).toBeEnabled();
});
