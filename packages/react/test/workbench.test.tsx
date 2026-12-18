import { fireEvent, render, screen } from "@testing-library/react";
import { expect, test } from "vitest";
import { Workbench } from "../stories/Workbench.js";

test("the ready SDK example starts a call without host application navigation", async () => {
  render(<Workbench scenario="ready" theme="dark" />);
  expect(screen.queryByRole("navigation", { name: "Workspace" })).toBeNull();
  fireEvent.click(screen.getByRole("button", { name: "Start call" }));
  expect(await screen.findByRole("button", { name: "Leave call" })).toBeEnabled();
});

test.each([
  ["handoff", "Delivery specialist"],
  ["human-handoff", "Support teammate"],
] as const)("starting the %s example connects the selected participant", async (startScenario, name) => {
  render(<Workbench scenario="ready" startScenario={startScenario} />);
  fireEvent.click(screen.getByRole("button", { name: "Start call" }));
  const participant = await screen.findByRole("button", { name: "View " + name + " details" });
  expect(participant).toHaveTextContent(/Connected|WebRTC/i);
});
