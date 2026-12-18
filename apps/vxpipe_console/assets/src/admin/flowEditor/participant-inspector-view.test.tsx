import { cleanup, fireEvent, render, screen } from "@testing-library/react";
import { afterEach, expect, test, vi } from "vitest";
import { ParticipantInspectorView } from "./participant-inspector-view";
import { HumanInspectorTabsView } from "./human-inspector-tabs";

afterEach(cleanup);

test("entry participants retain the inspector without a delete action", () => {
  render(<ParticipantInspectorView kind="human" name="Caller" readOnly={false}
    renderSource={({ heading, actions }) => <>{heading}{actions}</>}>Settings</ParticipantInspectorView>);
  expect(screen.getByText("Human destination")).toBeVisible();
  expect(screen.queryByRole("button", { name: "Delete participant" })).toBeNull();
});

test("human settings delegate the data tab and retain issue counts", () => {
  const onTabChange = vi.fn();
  render(<HumanInspectorTabsView active="connection" onTabChange={onTabChange} counts={{ data: 2 }}
    connection="Phone" data="Keys" voice="Models" presence="Policy" />);
  const tab = screen.getByRole("tab", { name: /Data/ });
  expect(tab).toHaveAttribute("aria-description", "2 issues");
  fireEvent.mouseDown(tab, { button: 0 });
  expect(onTabChange).toHaveBeenCalledWith("data");
});
