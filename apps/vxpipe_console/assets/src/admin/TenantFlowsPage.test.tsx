import { cleanup, fireEvent, render, screen, within } from "@testing-library/react";
import { afterEach, expect, test, vi } from "vitest";

import { AdminLayoutContext } from "./AdminLayoutContext";
import { TenantFlowsPage } from "./TenantFlowsPage";
import { TenantFlowsStory } from "./TenantFlowsStory";
import type { TenantFlowsPageState } from "./flowTypes";

afterEach(() => {
  cleanup();
  window.history.replaceState({}, "", "/");
});

const populated: TenantFlowsPageState = {
  status: "ready",
  tenant: { key: "tn_demo_01", name: "Demo workspace" },
  flows: [
    {
      id: "delivery-rescheduling",
      name: "Delivery rescheduling",
      latestRevision: 4,
      publishedRevision: 3,
      callCount: 5,
      updatedAt: "2026-09-16T08:40:00.000Z",
    },
    {
      id: "appointment-reminders",
      name: "Appointment reminders",
      latestRevision: 2,
      publishedRevision: 2,
      callCount: 2,
      updatedAt: "2026-09-15T10:20:00.000Z",
    },
    {
      id: "returns-intake",
      name: null,
      latestRevision: 1,
      publishedRevision: null,
      callCount: 1,
      updatedAt: "2026-09-14T03:15:00.000Z",
    },
  ],
  pagination: {
    label: "1–3 of 3",
    hasPrevious: false,
    hasNext: true,
  },
};

test("keeps tenant context and real flow links visible", () => {
  const selectFlow = vi.fn();

  render(
    <TenantFlowsPage
      onSelectFlow={selectFlow}
      state={populated}
    />,
  );

  expect(screen.getByRole("heading", { name: "Flows" })).toBeVisible();
  expect(screen.getByRole("columnheader", { name: "Name" })).toBeVisible();
  expect(screen.queryByRole("columnheader", { name: "Version" })).not.toBeInTheDocument();
  expect(screen.getByRole("columnheader", { name: "Calls" })).toBeVisible();
  expect(screen.queryByText("Flow")).not.toBeInTheDocument();
  expect(screen.queryByText("Revision")).not.toBeInTheDocument();
  expect(screen.getByRole("link", { name: "Tenants" })).toHaveAttribute(
    "href",
    "/admin",
  );
  expect(screen.getByText("Demo workspace")).toBeVisible();
  expect(screen.getByRole("link", { name: "Flows" })).toHaveAttribute(
    "aria-current",
    "page",
  );
  expect(screen.getByRole("link", { name: "Calls" })).toHaveAttribute(
    "href",
    "/admin/tenants/tn_demo_01/calls",
  );

  const flowCalls = screen.getByRole("link", {
    name: /view 5 calls for delivery rescheduling/i,
  });
  expect(flowCalls).toHaveAttribute(
    "href",
    "/t/tn_demo_01/calls?flow_id=delivery-rescheduling",
  );

  fireEvent.click(flowCalls);
  expect(selectFlow).toHaveBeenCalledWith("delivery-rescheduling");
});

test("shows publication versions with saved-change status", () => {
  render(<TenantFlowsPage state={populated} />);

  expect(screen.getByText("v2 Published")).toBeVisible();
  const changed = screen.getByRole("row", { name: /Delivery rescheduling/ });
  expect(within(changed).getByText("v3 · Unpublished changes")).toBeVisible();
  expect(screen.queryByText("Draft changes")).not.toBeInTheDocument();
  expect(screen.getByText("Draft")).toBeVisible();
  expect(
    screen.getByRole("link", { name: "View 1 calls for Untitled flow" }),
  ).toBeVisible();
});

test("keeps empty and unavailable flow results distinct", () => {
  const { rerender } = render(
    <TenantFlowsPage
      state={{
        status: "ready",
        tenant: populated.tenant,
        flows: [],
        pagination: null,
      }}
    />,
  );

  expect(screen.getByText("No flows yet")).toBeVisible();
  expect(screen.queryByRole("alert")).not.toBeInTheDocument();

  rerender(
    <TenantFlowsPage
      state={{
        status: "unavailable",
        tenant: populated.tenant,
        message: "Flows could not be loaded.",
      }}
    />,
  );

  expect(screen.getByRole("alert")).toHaveTextContent(
    "Flows could not be loaded.",
  );
  expect(screen.queryByText("No flows yet")).not.toBeInTheDocument();
});

test("flow pagination invokes only valid actions", () => {
  const previous = vi.fn();
  const next = vi.fn();

  render(
    <TenantFlowsPage
      onNextPage={next}
      onPreviousPage={previous}
      state={populated}
    />,
  );

  fireEvent.click(screen.getByRole("button", { name: "Previous page" }));
  fireEvent.click(screen.getByRole("button", { name: "Next page" }));

  expect(previous).not.toHaveBeenCalled();
  expect(next).toHaveBeenCalledOnce();
});

test("loading removes stale flow actions", () => {
  render(
    <TenantFlowsPage
      state={{ status: "loading", tenant: populated.tenant }}
    />,
  );

  expect(screen.getByRole("main")).toHaveAttribute("aria-busy", "true");
  expect(screen.queryByRole("link", { name: /^view .* calls for /i })).not.toBeInTheDocument();
});

test("the paginated flow story reaches its advertised final page", () => {
  render(
    <TenantFlowsStory scenario="paginated" theme="dark" />,
  );

  fireEvent.click(screen.getByRole("button", { name: "Next page" }));
  fireEvent.click(screen.getByRole("button", { name: "Next page" }));

  expect(screen.getByText("9–12 of 12")).toBeVisible();
  expect(screen.getByRole("button", { name: "Next page" })).toBeDisabled();
});

test("flow story links record forward and back destinations without replacing the preview", () => {
  window.history.replaceState(
    {},
    "",
    "/iframe.html?id=admin-tenant-flows--populated",
  );
  render(<TenantFlowsStory scenario="populated" theme="dark" />);

  fireEvent.click(
    screen.getByRole("link", {
      name: /view 5 calls for delivery rescheduling/i,
    }),
  );
  expect(window.location.pathname).toBe("/iframe.html");
  expect(window.location.hash).toBe(
    "#/admin/tenants/tn_demo_01/calls?flow_id=delivery-rescheduling",
  );

  fireEvent.click(screen.getByRole("link", { name: "Tenants" }));
  expect(window.location.hash).toBe("#/admin");
});

test("groups New flow with the workspace page title", () => {
  render(
    <AdminLayoutContext.Provider value={true}>
      <TenantFlowsPage state={populated} onNewFlow={vi.fn()} />
    </AdminLayoutContext.Provider>,
  );

  const title = screen.getByRole("heading", { name: "Flows", level: 1 });
  expect(title.closest("header")).toContainElement(screen.getByRole("link", { name: "New flow" }));
});

test("offers new and edit links while preserving the separate calls link", () => {
  const navigate = vi.fn();
  render(<TenantFlowsPage state={populated} onEditFlow={navigate} onNewFlow={() => navigate("new")} />);
  expect(screen.getByRole("link", { name: "New flow" })).toHaveAttribute("href", "/admin/tenants/tn_demo_01/flows/new");
  const edit = screen.getByRole("link", { name: "Delivery rescheduling" });
  expect(edit).toHaveAttribute("href", "/admin/tenants/tn_demo_01/flows/delivery-rescheduling");
  fireEvent.click(edit); expect(navigate).toHaveBeenCalledWith("delivery-rescheduling");
  expect(screen.getByRole("link", { name: "View 5 calls for Delivery rescheduling" })).toHaveAttribute("href", "/t/tn_demo_01/calls?flow_id=delivery-rescheduling");
});

test("flow list omits identifiers from visible columns", () => {
  render(<TenantFlowsPage state={populated} />);
  expect(screen.queryByRole("columnheader", { name: "ID" })).not.toBeInTheDocument();
  expect(screen.queryByText("delivery-rescheduling", { exact: true })).not.toBeInTheDocument();
});
