import { cleanup, fireEvent, render, screen } from "@testing-library/react";
import { MemoryRouter } from "react-router";
import { afterEach, expect, it, vi } from "vitest";
import { IntegrationsDirectory } from "./IntegrationsDirectory";

afterEach(cleanup);

it("opens custom MCP setup from Platform Services for an installation writer", async () => {
  const inventory = {
    tenant: null, installation_version: "0.1.0", directory_status: "local",
    connections: [], mcp_connections: [], local_items: [], fallback_items: [], page: null,
  };
  const fetcher = vi.fn(async () => Response.json(inventory));
  render(<MemoryRouter initialEntries={["/platform/services"]}>
    <IntegrationsDirectory tenantKey={null} actorId="operator" canManageMcps
      csrfToken="fixture" onManage={vi.fn()} fetchImpl={fetcher} />
  </MemoryRouter>);
  fireEvent.click(await screen.findByRole("button", { name: "Connect other MCP" }));
  expect(screen.getByLabelText("MCP server URL")).toBeVisible();
});
