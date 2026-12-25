import { composeStories } from "@storybook/react-vite";
import { cleanup, fireEvent, render, screen } from "@testing-library/react";
import { afterEach, expect, test } from "vitest";
import * as panels from "./SettingsPanels.stories";
import * as agents from "./AgentInspector.stories";

const { SavedVoice, KnownVoicesFixture } = composeStories(panels);
const { VoiceAndModel } = composeStories(agents);
afterEach(cleanup);

test.each([SavedVoice, VoiceAndModel])("resolves saved voices in $storyName", async Story => {
  render(<Story />);
  expect(await screen.findByRole("button", { name: "Voice: Haley" })).toBeEnabled();
});

test("listed voices can be changed through the production picker", async () => {
  render(<KnownVoicesFixture />);
  fireEvent.click(await screen.findByRole("button", { name: "Voice: Alpha" }));
  fireEvent.click(await screen.findByRole("radio", { name: /Beta/ }));
  fireEvent.click(screen.getByRole("button", { name: "Use voice" }));
  expect(await screen.findByRole("button", { name: "Voice: Beta" })).toBeEnabled();
});

test("the Morse model offers its single catalog voice", async () => {
  const initial = structuredClone(SavedVoice.args.initial!);
  initial.flowDefinition.defaults!.capabilities!.text_to_speech = { provider: "morse_code_api", model: "morse_v1" };
  render(<SavedVoice initial={initial} />);
  fireEvent.click(await screen.findByRole("button", { name: "Voice: Choose a voice" }));
  fireEvent.click(await screen.findByRole("radio", { name: /Morse 700 Hz/ }));
  fireEvent.click(screen.getByRole("button", { name: "Use voice" }));
  expect(await screen.findByRole("button", { name: "Voice: Morse 700 Hz" })).toBeEnabled();
});
