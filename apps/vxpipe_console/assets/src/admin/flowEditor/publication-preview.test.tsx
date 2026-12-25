import { publicationFixture } from "./publication-fixture";
import { cleanup, fireEvent, render, screen } from "@testing-library/react";
import { afterEach, expect, test, vi } from "vitest";
import type { FlowCanvasProps } from "./flow-canvas";
import publication from "./publication-preview.stories";

vi.mock("./flow-canvas", () => ({
  FlowCanvas: ({ onSelectNode }: FlowCanvasProps) => <button onClick={() => onSelectNode("intake")}>Select intake</button>,
}));
afterEach(cleanup);

test("publication preview edits the production inspector and publishes a saved revision", async () => {
  render(<publication.component state="published" theme="light" />);
  const button = (name: string) => screen.getByRole("button", { name });
  expect(button("v6 Published")).toBeVisible();
  expect(screen.queryByRole("button", { name: "Save draft" })).toBeNull();
  fireEvent.click(button("Select intake"));
  fireEvent.change(screen.getByRole("textbox", { name: "Prompt" }), {
    target: { value: "Welcome the caller and help them schedule an appointment. Confirm the date and time they prefer, then repeat their booking details." },
  });
  expect(screen.getByText("Unsaved changes")).toBeVisible();
  fireEvent.keyDown(button("More actions"), { key: "ArrowDown" });
  fireEvent.click(await screen.findByRole("menuitem", { name: "Save as draft" }));
  expect(await screen.findByRole("button", { name: "v6 · Unpublished changes" })).toBeVisible();
  fireEvent.click(button("Publish"));
  fireEvent.click(await screen.findByRole("button", { name: "v7 Published" }));
  expect(await screen.findByRole("dialog", { name: "Version history" })).toHaveTextContent("Showing 3 recent published versions");
});

test("reordering JSON keys keeps the live version after saving and publishing", async () => {
  const { snapshot, execute } = publicationFixture("published");
  const { name, ...rest } = snapshot.document.flowDefinition;
  const flowDefinition = { ...rest, name };
  const signal = new AbortController().signal;
  const draft = await execute({ action: "save", id: 1, flowDefinition }, signal);
  expect(draft.publication?.unpublishedChanges).toBe(false);
  const published = await execute({ action: "publish", id: 2, flowDefinition, revision: draft.revision }, signal);
  expect(published.publication?.version).toBe(6);
  expect(published.publication?.history).toEqual(snapshot.saved.publication.history);
});
