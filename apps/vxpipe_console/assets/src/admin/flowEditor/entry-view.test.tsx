import { cleanup, fireEvent, render, screen } from "@testing-library/react";
import { afterEach, expect, test, vi } from "vitest";
import { modelCatalogFixture } from "../modelCatalogFixtures";
import { EntryOpeningView } from "./entry-opening";
import { EntryKeypadView } from "./entry-keypad";

afterEach(cleanup);

test("entry audio delegates URL edits without a source document", () => {
  const changeUrl = vi.fn();
  render(<EntryOpeningView catalog={modelCatalogFixture} readOnly={false} opening={{ type: "file_url", url: "" }}
    changeOpening={vi.fn()} changeUrl={changeUrl} changeText={vi.fn()} changeVoice={vi.fn()} />);
  fireEvent.change(screen.getByRole("textbox"), { target: { value: "https://example.org/a.wav" } });
  expect(changeUrl).toHaveBeenCalledWith("https://example.org/a.wav");
});

test("entry keypad delegates wait in milliseconds", () => {
  const onWait = vi.fn();
  render(<EntryKeypadView keypad={<div>Key bindings</div>} readOnly={false}
    timing={{ waitMs: 7000, noKey: "hangup", handler: "Intake", onWait, onNoKey: vi.fn() }} />);
  const wait = screen.getByRole("spinbutton");
  expect(wait).toHaveValue(7);
  fireEvent.change(wait, { target: { value: "3" } });
  expect(onWait).toHaveBeenCalledWith(3000);
});
