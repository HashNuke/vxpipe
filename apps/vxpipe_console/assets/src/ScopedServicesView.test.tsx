import { cleanup, fireEvent, render, screen } from "@testing-library/react";
import { afterEach, expect, test, vi } from "vitest";
import { ScopedServicesView } from "./ScopedServicesApp";

afterEach(cleanup);

test("the setup view renders projected bindings and hands navigation back to its host", () => {
  const edit = vi.fn();
  const flows = vi.fn();
  render(<ScopedServicesView inline loading={false} dialogOpen={false}
    bindings={[{ id: "secondary", providerName: "Google", name: "secondary", edit }]}
    footer={{ ready: true, flows, inventory: vi.fn() }}>
    <p>Directory</p>
  </ScopedServicesView>);
  expect(screen.getByText("Ready for voice samples")).toBeVisible();
  fireEvent.click(screen.getByRole("button", { name: /Google: secondary/ }));
  fireEvent.click(screen.getByRole("button", { name: "View flows" }));
  expect(edit).toHaveBeenCalledOnce();
  expect(flows).toHaveBeenCalledOnce();
});
