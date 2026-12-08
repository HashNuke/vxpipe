import { cleanup, fireEvent, render, screen } from "@testing-library/react";
import { afterEach, expect, test, vi } from "vitest";

import { ServiceInventory } from "./ServiceInventory";
import { TenantServicesPage } from "./TenantServicesPage";
import { demoTenant } from "./flowFixtures";
import type { ServiceInventoryItem } from "./serviceTypes";

afterEach(cleanup);

function morseService(overrides: Partial<ServiceInventoryItem> = {}): ServiceInventoryItem {
  return {
    id: "morse-1",
    credentialId: "morse-1",
    name: "MorseCode API",
    provider: "morse_code_api",
    credentialName: "morse_code_api",
    credentialPreview: [],
    lastValidatedAt: null,
    updatedAt: "2026-09-17T03:00:00.000Z",
    ...overrides,
  };
}

test("editing a Morse connection displays its saved base URL without secrets", async () => {
  const probe = vi.fn().mockResolvedValue({status: "valid"});
  const loader = vi.fn(async () => "https://morse.example.test");
  render(
    <TenantServicesPage
      state={{
        status: "ready",
        tenant: demoTenant,
        setup: { open: false, status: "idle", resultVersion: 0 },
        services: [morseService()],
        morseProviderEnabled: true,
      }}
      onTestCredential={probe}
      onLoadMorseBaseUrl={loader}
    />,
  );

  fireEvent.click(screen.getByRole("button", { name: "Edit MorseCode API credentials" }));

  expect(loader).toHaveBeenCalledTimes(1);
  expect(await screen.findByDisplayValue("https://morse.example.test")).toBeVisible();
  expect(screen.getByLabelText("Base URL")).toBeVisible();
  expect(screen.queryByLabelText("API key")).not.toBeInTheDocument();
  fireEvent.click(screen.getByRole("button", {name: "Test connection"}));
  expect(probe).toHaveBeenCalledWith({ provider: "morse_code_api", values: { baseUrl: "https://morse.example.test" } });
});

test("URL-only Morse connections expose zero key fields in the inventory", () => {
  const urlOnly = morseService({
    credentialPreview: [{ label: "API key", format: "masked" }],
  });
  render(<ServiceInventory services={[urlOnly]} timezone="UTC" />);
  expect(screen.queryByText("API key:")).not.toBeInTheDocument();
  expect(screen.queryByText("******")).not.toBeInTheDocument();
});
