import { cleanup, render, screen } from "@testing-library/react";
import { MemoryRouter } from "react-router";
import { afterEach, expect, it, vi } from "vitest";
import { IntegrationsDirectory } from "./IntegrationsDirectory";
import type { IntegrationFetch } from "./useInventory";

afterEach(cleanup);

const inventory = { tenant: { key: "tenant-a", name: "Tenant A" }, installation_version: "0.1.0", directory_status: "local",
  connections: [], mcp_connections: [], page: null, local_items: [], fallback_items: [] };

it("keeps the connected integrations directory free of data request setup", async () => {
  const calls = vi.fn<IntegrationFetch>(async url =>
    Response.json(String(url).endsWith("/categories") ? { categories: [] } : inventory));
  render(<MemoryRouter initialEntries={["/t/tenant-a/services"]}>
    <IntegrationsDirectory tenantKey="tenant-a" csrfToken="test" canEdit fetchImpl={calls} onManage={vi.fn()} />
  </MemoryRouter>);
  await screen.findByText("No connected integrations");
  expect(screen.queryByText("Data requests")).toBeNull();
  expect(screen.queryByRole("button", { name: "Manage destinations" })).toBeNull();
  expect(calls.mock.calls.some(([target]) => String(target).includes("data-destinations"))).toBe(false);
});
