import { cleanup, fireEvent, render, screen } from "@testing-library/react";
import { afterEach, expect, test, vi } from "vitest";
import { FlowSourceSheet } from "./source-view";
import { ParticipantSourceView } from "./participant-source";

afterEach(cleanup);

test("the flow sheet delegates download without a source document", () => {
  const download = vi.fn();
  render(<FlowSourceSheet open onOpenChange={vi.fn()} readOnly exportText="{}" download={download} editor="Source" />);
  fireEvent.click(screen.getByRole("button", { name: "Download JSON" }));
  expect(download).toHaveBeenCalledOnce();
});

test("participant JSON indicates an unapplied draft and delegates toggling", () => {
  const onToggle = vi.fn();
  render(<ParticipantSourceView heading="Agent" name="Desk" json hasDraft onToggle={onToggle}
    readOnly={false} editor="JSON draft">Fields</ParticipantSourceView>);
  const toggle = screen.getByRole("button", { name: "Participant JSON" });
  expect(toggle).toHaveTextContent("•");
  expect(screen.queryByText("Fields")).toBeNull();
  fireEvent.click(toggle);
  expect(onToggle).toHaveBeenCalledOnce();
});
