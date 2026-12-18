import { cleanup, fireEvent, render, screen } from "@testing-library/react";
import { afterEach, expect, test, vi } from "vitest";
import { ApiKeyTenantPickerView } from "./ApiKeyTenantPicker";

afterEach(cleanup);

test("the open picker renders a supplied page and forwards selection and pagination", () => {
  const tenant = { key: "acme", name: "Acme" };
  const onSelect = vi.fn();
  const onMore = vi.fn();
  const onOpen = vi.fn();
  render(<ApiKeyTenantPickerView open onOpen={onOpen} selected={null} disabled={false}
    query="" onQuery={vi.fn()} state="ready" items={[tenant]} onMore={onMore} onSelect={onSelect} />);
  fireEvent.click(screen.getByRole("option", { name: "Load more" }));
  expect(onMore).toHaveBeenCalledOnce();
  fireEvent.click(screen.getByRole("option", { name: "Acme" }));
  expect(onSelect).toHaveBeenCalledWith(tenant);
  expect(onOpen).toHaveBeenCalledWith(false);
});
