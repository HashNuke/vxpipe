import { cleanup, fireEvent, render, screen } from "@testing-library/react";
import { afterEach, expect, test, vi } from "vitest";
import { RenameField } from "./rename-field";
import { ParticipantNameField } from "./participant-name-field";
import { canonicalParticipantName } from "./participant-names";
import { editorFixture } from "./editorFixtures";

afterEach(cleanup);

function renderRename(name: string, onRename: (next: string) => void, normalize?: (value: string) => string) {
  render(<RenameField name={name} label="Field name" path={["field"]} onRename={onRename} normalize={normalize} />);
  return screen.getByRole("textbox", { name: "Field name" });
}

test("Escape then retype then blur still commits the next edit", () => {
  const onRename = vi.fn();
  const input = renderRename("Support", onRename);
  fireEvent.change(input, { target: { value: "Junk" } });
  fireEvent.keyDown(input, { key: "Escape" });
  expect(input).toHaveValue("Support");
  fireEvent.change(input, { target: { value: "Support desk" } });
  fireEvent.blur(input);
  expect(onRename).toHaveBeenCalledTimes(1);
  expect(onRename).toHaveBeenCalledWith("Support desk");
});

test("generic renames preserve an exact leading-space spelling", () => {
  const onRename = vi.fn();
  const input = renderRename("field", onRename);
  fireEvent.change(input, { target: { value: " field" } });
  fireEvent.blur(input);
  expect(onRename).toHaveBeenCalledTimes(1);
  expect(onRename).toHaveBeenCalledWith(" field");
});

test("generic renames preserve an exact decomposed spelling", () => {
  const composed = "é";
  const decomposed = "é";
  expect(decomposed.normalize("NFC")).toBe(composed);
  expect(decomposed).not.toBe(composed);
  const onRename = vi.fn();
  const input = renderRename(composed, onRename);
  fireEvent.change(input, { target: { value: decomposed } });
  fireEvent.blur(input);
  expect(onRename).toHaveBeenCalledTimes(1);
  expect(onRename).toHaveBeenCalledWith(decomposed);
});

test("participant normalization still treats trim/NFC-only edits as unchanged", () => {
  const onRename = vi.fn();
  const input = renderRename("Support", onRename, canonicalParticipantName);
  fireEvent.change(input, { target: { value: "  Support  " } });
  fireEvent.blur(input);
  expect(onRename).not.toHaveBeenCalled();
});

test("ParticipantNameField suppresses whitespace-only edits but commits Escape-retype", () => {
  const initial = structuredClone(editorFixture);
  if (initial.flowDefinition.participants.intake?.type === "agent") initial.flowDefinition.participants.intake.name = "Support";
  const onChange = vi.fn();
  const { unmount } = render(<ParticipantNameField document={initial} onChange={onChange} participantKey="intake" />);
  const input = screen.getByRole("textbox", { name: "Agent name" });
  expect(input).toHaveValue("Support");
  fireEvent.change(input, { target: { value: "  Support  " } });
  fireEvent.blur(input);
  expect(onChange).not.toHaveBeenCalled();
  unmount();

  const onRetype = vi.fn();
  render(<ParticipantNameField document={initial} onChange={onRetype} participantKey="intake" />);
  const retry = screen.getByRole("textbox", { name: "Agent name" });
  fireEvent.change(retry, { target: { value: "Junk" } });
  fireEvent.keyDown(retry, { key: "Escape" });
  fireEvent.change(retry, { target: { value: "Support desk" } });
  fireEvent.blur(retry);
  expect(onRetype).toHaveBeenCalledTimes(1);
  expect(onRetype.mock.calls[0]![0].flowDefinition.participants.intake).toMatchObject({ name: "Support desk" });
});
