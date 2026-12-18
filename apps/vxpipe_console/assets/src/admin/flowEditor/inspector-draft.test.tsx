import { cleanup, render, screen } from "@testing-library/react";
import { afterEach, expect, test } from "vitest";
import { DetachedParticipantView } from "./inspector";

afterEach(cleanup);

test("a draft for the new entry directs the author to call settings", () => {
  render(<DetachedParticipantView participantKey="caller" entry
    renderSource={({ heading, children }) => <>{heading}{children}</>} />);
  expect(screen.getByText("Unapplied participant edit")).toBeVisible();
  expect(screen.getByText(/configured in Call settings/)).toBeVisible();
});
