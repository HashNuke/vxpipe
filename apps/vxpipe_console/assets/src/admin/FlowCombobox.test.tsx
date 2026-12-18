import { act, cleanup, fireEvent, render, screen, waitFor } from "@testing-library/react";
import { afterEach, expect, test, vi } from "vitest";
import { FlowCombobox, FlowComboboxView } from "./FlowCombobox";
afterEach(cleanup);

test("searches the remote directory and loads subsequent pages", async () => {
  const search = vi.fn(async (query: string, page: number) => ({
    options: [{ id: `${page}`, name: query ? `Result ${page}` : "Initial" }], hasMore: page === 1,
  }));
  const select = vi.fn();
  render(<FlowCombobox options={[]} selectedId={null} unknownSelection={false} search={search} onSelect={select} />);
  fireEvent.click(screen.getByRole("combobox"));
  expect(await screen.findByRole("option", { name: "Initial" })).toBeVisible();
  fireEvent.change(screen.getByPlaceholderText("Search flows…"), { target: { value: "intake" } });
  expect(await screen.findByRole("option", { name: "Result 1" })).toBeVisible();
  fireEvent.click(screen.getByRole("button", { name: "Load more" }));
  expect(await screen.findByRole("option", { name: "Result 2" })).toBeVisible();
  expect(screen.getByRole("option", { name: "Result 1" })).toBeVisible();
  fireEvent.click(screen.getByRole("option", { name: "Result 2" }));
  expect(select).toHaveBeenCalledWith("2");
  await waitFor(() => expect(search).toHaveBeenLastCalledWith("intake", 2, expect.any(AbortSignal)));
});

test("ignores stale searches and distinguishes errors from no matches", async () => {
  let resolveOld: ((value: { options: { id: string; name: string }[]; hasMore: boolean }) => void) | undefined;
  const search = vi.fn((query: string) => query === "" ? new Promise<{ options: { id: string; name: string }[]; hasMore: boolean }>((resolve) => { resolveOld = resolve; }) : query === "broken" ? Promise.reject(new Error("offline")) : Promise.resolve({ options: [], hasMore: false }));
  render(<FlowCombobox options={[]} selectedId={null} unknownSelection={false} search={search} />);
  fireEvent.click(screen.getByRole("combobox"));
  await waitFor(() => expect(resolveOld).toBeDefined());
  fireEvent.change(screen.getByPlaceholderText("Search flows…"), { target: { value: "missing" } });
  expect(await screen.findByText("No flows found.")).toBeVisible();
  await act(async () => { resolveOld?.({ options: [{ id: "stale", name: "Stale" }], hasMore: false }); });
  expect(screen.queryByRole("option", { name: "Stale" })).not.toBeInTheDocument();
  fireEvent.change(screen.getByPlaceholderText("Search flows…"), { target: { value: "broken" } });
  expect(await screen.findByRole("alert")).toHaveTextContent("Flows could not be loaded.");
  expect(screen.queryByText("No flows found.")).not.toBeInTheDocument();
});

test("the picker displays supplied matches without applying a second local filter", () => {
  const onSelect = vi.fn();
  render(<FlowComboboxView open onOpen={vi.fn()} query="synonym" onQuery={vi.fn()}
    selectedId={null} selectedLabel="All flows" unknownSelection={false} onSelect={onSelect}
    options={[{ id: "one", name: "Appointments" }]} status="ready" />);
  fireEvent.click(screen.getByRole("option", { name: "Appointments" }));
  expect(onSelect).toHaveBeenCalledWith("one");
});
