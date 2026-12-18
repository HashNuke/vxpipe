import { fireEvent, render, screen } from "@testing-library/react";
import { expect, test, vi } from "vitest";
import { DeviceControlsView } from "../src/DeviceControls.js";

test("denied input leaves speaker control available and exposes device errors", () => {
  const toggleSpeaker = vi.fn();
  render(<DeviceControlsView
    microphone="denied" speakerMuted={false} inputDevice="" outputDevice=""
    devices={{ inputs: [], outputs: [], outputSelection: false }}
    onToggleSpeaker={toggleSpeaker} error="Change failed" theme="light"
    onSelectInput={vi.fn()} onSelectOutput={vi.fn()}
  />);
  expect(screen.getByRole("button", { name: "Enable microphone" })).toBeDisabled();
  fireEvent.click(screen.getByRole("button", { name: "Mute speaker" }));
  expect(toggleSpeaker).toHaveBeenCalledOnce();
  expect(screen.getByRole("alert")).toHaveTextContent("Change failed");
});
