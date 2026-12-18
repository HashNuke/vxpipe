import { cleanup, fireEvent, render, screen } from "@testing-library/react";
import { afterEach, expect, test, vi } from "vitest";
import { AgentModelsPanelView } from "./agent-models-panel";
import { ParticipantCapabilitiesView } from "./participant-capabilities";

afterEach(cleanup);

test("agent models keep inactive selections visible beside the inherited model", async () => {
  const onMode = vi.fn();
  render(<AgentModelsPanelView participantKey="agent" selected="llm" readOnly={false} onMode={onMode}
    active="Active model" inactive={[{ kind: "speech_to_speech", field: "Saved model" }]} decisions="Decisions" />);
  expect(screen.getByText("Saved model")).toBeVisible();
  fireEvent.keyDown(screen.getByRole("combobox"), { key: "ArrowDown" });
  fireEvent.click(await screen.findByRole("option", { name: "Inherit from call settings" }));
  expect(onMode).toHaveBeenCalledWith("inherit");
});

test("human voice settings explain the private briefing", () => {
  render(<ParticipantCapabilitiesView human fields={[{ kind: "text_to_speech", field: "Speaker" }]} />);
  expect(screen.getByText(/private briefing/)).toBeVisible();
});
