import { act, cleanup, fireEvent, render, screen, within } from "@testing-library/react";
import { afterEach, expect, test, vi } from "vitest";
import inventory, { SlowSettings } from "../stories/platformIntegrations/Integrations.stories";

afterEach(() => {
  cleanup();
  vi.useRealTimers();
});

test("slow settings delays the selected binding while leaving the inventory available", async () => {
  render(<inventory.component {...SlowSettings.args} />);
  const edit = await screen.findByRole("button", { name: /Edit Google AI Studio/ });
  vi.useFakeTimers();
  await act(async () => { fireEvent.click(edit); });
  expect(within(screen.getByRole("dialog")).getByRole("status")).toHaveTextContent("Loading integration settings");
  await act(async () => { await vi.advanceTimersByTimeAsync(SlowSettings.args!.settingsDelay!); });
  expect(screen.queryByText("Loading integration settings…")).toBeNull();
  expect(screen.getByRole("dialog")).toHaveTextContent("Google AI Studio");
});
