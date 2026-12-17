import {
  cleanup,
  fireEvent,
  render,
  screen,
  waitFor,
  within,
} from "@testing-library/react";
import { afterEach, expect, test, vi } from "vitest";

import { FlowCallsPage } from "./FlowCallsPage";
import { FlowCallsStory } from "./FlowCallsStory";
import type { FlowCallsPageState } from "./callTypes";

afterEach(() => {
  cleanup();
  window.history.replaceState({}, "", "/");
});

const populated: FlowCallsPageState = {
  status: "ready",
  tenant: { key: "tn_demo_01", name: "Demo workspace", timezone: "UTC" },
  flows: [
    { id: "delivery-rescheduling", name: "Delivery rescheduling" },
    { id: "appointment-reminders", name: "Appointment reminders" },
  ],
  selectedFlowId: null,
  calls: [
    {
      id: "018f27cb-6f87-7d1c-a61f-8873cb667342",
      direction: "incoming",
      phoneNumber: "+15550001001",
      flowId: "delivery-rescheduling",
      flowName: "Delivery rescheduling",
      flowRevision: 3,
      state: "ongoing",
      createdAt: "2026-09-17T02:20:00.000Z",
    },
    {
      id: "018f27a2-51d5-77c9-a44f-e5c648bf8495",
      direction: "outgoing",
      phoneNumber: "+15550001002",
      flowId: "delivery-rescheduling",
      flowName: "Delivery rescheduling",
      flowRevision: 2,
      state: "ended",
      createdAt: "2026-09-16T08:00:00.000Z",
    },
    {
      id: "018f2791-f803-781c-9e96-35cc46d612cc",
      direction: "web",
      phoneNumber: null,
      flowId: "delivery-rescheduling",
      flowName: "Delivery rescheduling",
      flowRevision: 4,
      state: "ended",
      createdAt: "2026-09-16T06:10:00.000Z",
    },
  ],
  pagination: {
    label: "1–3 of 3",
    hasPrevious: false,
    hasNext: true,
  },
};

test("shows tenant navigation and opens call links in separate tabs", () => {
  render(<FlowCallsPage state={populated} />);

  expect(screen.getByRole("heading", { name: "Calls" })).toBeVisible();
  expect(screen.getByRole("link", { name: "Tenants" })).toHaveAttribute(
    "href",
    "/admin",
  );
  expect(screen.getByRole("link", { name: "Demo workspace" })).toHaveAttribute(
    "href",
    "/admin/tenants/tn_demo_01",
  );
  expect(
    screen.getByRole("link", { name: "Flows" }),
  ).toHaveAttribute("href", "/admin/tenants/tn_demo_01/flows");
  expect(screen.getByRole("link", { name: "Calls" })).toHaveAttribute(
    "aria-current",
    "page",
  );
  expect(screen.getByRole("link", { name: "Services" })).toHaveAttribute(
    "href",
    "/admin/tenants/tn_demo_01/services",
  );
  expect(screen.queryByText(/Across all revisions/i)).not.toBeInTheDocument();
  expect(screen.queryByText(/published r3/i)).not.toBeInTheDocument();

  const call = screen.getByRole("link", {
    name: /open call 018f27cb/i,
  });
  expect(call).toHaveAttribute(
    "href",
    "/admin/tenants/tn_demo_01/calls/018f27cb-6f87-7d1c-a61f-8873cb667342",
  );
  expect(call).toHaveAttribute("target", "_blank");
  expect(call).toHaveAttribute("rel", "noopener noreferrer");
  expect(call).toHaveAccessibleName(/opens in a new tab/i);
});

test("searches, selects, and resets a flow filter through injected actions", async () => {
  const selectFlow = vi.fn();

  const view = render(
    <FlowCallsPage
      onSelectFlow={selectFlow}
      state={populated}
    />,
  );

  fireEvent.click(screen.getByRole("combobox", { name: "Flow" }));
  const search = within(await screen.findByRole("dialog")).getByPlaceholderText(
    "Search flows…",
  );
  expect(search).toHaveAttribute("aria-label", "Search flows");
  fireEvent.change(search, {
    target: { value: "appointment" },
  });
  expect(
    screen.getByRole("option", { name: "Appointment reminders" }),
  ).toBeVisible();
  expect(
    screen.queryByRole("option", { name: "Delivery rescheduling" }),
  ).not.toBeInTheDocument();
  fireEvent.click(
    await screen.findByRole("option", { name: "Appointment reminders" }),
  );
  expect(selectFlow).toHaveBeenCalledWith("appointment-reminders");

  view.rerender(
    <FlowCallsPage
      onSelectFlow={selectFlow}
      state={{ ...populated, selectedFlowId: "delivery-rescheduling" }}
    />,
  );
  expect(screen.queryByRole("button", { name: "Show all calls" })).not.toBeInTheDocument();
  expect(screen.queryByText("Flow", { exact: true })).not.toBeInTheDocument();
  fireEvent.click(screen.getByRole("combobox", { name: "Flow" }));
  fireEvent.click(await screen.findByRole("option", { name: "All flows" }));
  expect(selectFlow).toHaveBeenLastCalledWith(null);
});

test("discloses when the flow filter contains only the bounded first page", () => {
  render(
    <FlowCallsPage
      state={{ ...populated, flowsTruncated: true }}
    />,
  );

  expect(screen.getByText(/first 100 flows/i)).toBeVisible();
  expect(screen.getByRole("link", { name: "Flows" })).toBeVisible();
});

test("keeps valid empty filters distinct from unknown filters", () => {
  const { rerender } = render(
    <FlowCallsPage
      state={{
        ...populated,
        selectedFlowId: "appointment-reminders",
        calls: [],
        pagination: null,
      }}
    />,
  );

  expect(screen.getByText("No matching calls")).toBeVisible();

  rerender(
    <FlowCallsPage
      state={{
        ...populated,
        selectedFlowId: "missing-flow",
        calls: [],
        pagination: null,
      }}
    />,
  );

  expect(screen.getByRole("alert")).toHaveTextContent(
    "This flow is not available",
  );
});

test("shows the compact call directory columns and only public lifecycle states", () => {
  render(<FlowCallsPage state={populated} />);

  expect(screen.getByText("Caller / destination")).toBeVisible();
  expect(screen.getByText("Call Info")).toBeVisible();
  expect(screen.getByText("State")).toBeVisible();
  expect(screen.getByText("Time (UTC)")).toBeVisible();
  expect(screen.getByText("Ongoing")).toBeVisible();
  expect(screen.getAllByText("Ended")).toHaveLength(2);
  expect(screen.queryByText("Archive")).not.toBeInTheDocument();
  expect(screen.queryByText("Duration")).not.toBeInTheDocument();
  expect(screen.getByText("v4")).toBeVisible();
});

test("shows local call time with a dash for an unfinished duration", () => {
  const createdAt = "2026-09-15T09:30:00.000Z";
  const { container } = render(
    <FlowCallsPage
      state={{
        ...populated,
        calls: [
          {
            id: "018f2708-76d2-72f5-885c-d2d62a8a8ea1",
            flowId: "delivery-rescheduling",
            flowName: "Delivery rescheduling",
            flowRevision: 1,
            state: "ongoing",
            direction: "incoming",
            phoneNumber: "+15550001001",
            createdAt,
          },
        ],
      }}
    />,
  );

  const time = container.querySelector(`time[datetime="${createdAt}"]`);
  expect(time).not.toBeNull();
  expect(time?.parentElement).toHaveTextContent("—");
  expect(time).not.toHaveTextContent(/ago/);
  expect(time).toHaveAttribute("title");
});

test("keeps empty and unavailable call results distinct", () => {
  const { rerender } = render(
    <FlowCallsPage
      state={{ ...populated, calls: [], pagination: null }}
    />,
  );

  expect(screen.getByText("No calls yet")).toBeVisible();
  expect(screen.queryByRole("alert")).not.toBeInTheDocument();

  rerender(
    <FlowCallsPage
      state={{
        status: "unavailable",
        tenant: populated.tenant,
        flows: populated.flows,
        selectedFlowId: null,
        message: "Calls could not be loaded.",
      }}
    />,
  );

  expect(screen.getByRole("alert")).toHaveTextContent(
    "Calls could not be loaded.",
  );
  expect(screen.queryByText("No calls yet")).not.toBeInTheDocument();
});

test("call pagination invokes only valid actions", () => {
  const previous = vi.fn();
  const next = vi.fn();

  render(
    <FlowCallsPage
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

test("loading removes stale call actions", () => {
  render(
    <FlowCallsPage
      state={{
        status: "loading",
        tenant: populated.tenant,
        flows: populated.flows,
        selectedFlowId: null,
      }}
    />,
  );

  expect(screen.getByRole("main")).toHaveAttribute("aria-busy", "true");
  expect(
    screen.queryByRole("link", { name: /^open call/i }),
  ).not.toBeInTheDocument();
});

test("the paginated call story reaches its advertised final page", () => {
  render(<FlowCallsStory scenario="paginated" theme="dark" />);

  fireEvent.click(screen.getByRole("button", { name: "Next page" }));
  fireEvent.click(screen.getByRole("button", { name: "Next page" }));

  expect(screen.getByText("9–12 of 12")).toBeVisible();
  expect(screen.getByRole("button", { name: "Next page" })).toBeDisabled();
});

test("the populated story includes working pagination", () => {
  render(<FlowCallsStory scenario="populated" theme="dark" />);

  expect(screen.getByText("1–9 of 27")).toBeVisible();
  fireEvent.click(screen.getByRole("button", { name: "Next page" }));
  expect(screen.getByText("10–18 of 27")).toBeVisible();
});

test("pagination preserves each call's recorded time", () => {
  render(<FlowCallsStory scenario="paginated" theme="dark" />);

  fireEvent.click(screen.getByRole("button", { name: "Next page" }));
  const rows = screen.getAllByRole("link", { name: /^open call/i });

  expect(rows).toHaveLength(4);
  expect(rows.every((row) => row.querySelector("time"))).toBe(true);
});

test("call story links to a standalone journey tab while preserving the directory", () => {
  window.history.replaceState(
    {},
    "",
    "/iframe.html?id=vxpipe-console-calls-calls--populated",
  );
  render(<FlowCallsStory scenario="populated" theme="dark" />);

  const call = screen.getByRole("link", { name: /open call 018f27cb/i });
  expect(call).toHaveAttribute("target", "_blank");
  const destination = new URL(
    call.getAttribute("href")!,
    window.location.origin,
  );
  expect(destination.pathname).toBe("/iframe.html");
  expect(destination.searchParams.get("id")).toBe(
    "vxpipe-console-calls-history--ongoing",
  );
  expect(destination.hash).toBe(
    "#/admin/tenants/tn_demo_01/calls/018f27cb-6f87-7d1c-a61f-8873cb667342",
  );
  fireEvent.click(call);
  expect(window.location.pathname).toBe("/iframe.html");
  expect(window.location.hash).toBe("");

  fireEvent.click(screen.getByRole("link", { name: "Demo workspace" }));
  expect(window.location.hash).toBe("#/admin/tenants/tn_demo_01/flows");
});

test("call story keeps the selected flow in its URL and visible results", async () => {
  window.history.replaceState({}, "", "/iframe.html?id=admin-calls--populated");
  render(<FlowCallsStory scenario="populated" theme="dark" />);

  fireEvent.click(screen.getByRole("combobox", { name: "Flow" }));
  fireEvent.click(
    await screen.findByRole("option", { name: "Appointment reminders" }),
  );

  expect(window.location.hash).toBe(
    "#/admin/tenants/tn_demo_01/calls?flow_id=appointment-reminders",
  );
  expect(screen.getAllByRole("link", { name: /^open call/i })).toHaveLength(2);
});

test("call story clears stale pagination when its flow filter changes", async () => {
  render(<FlowCallsStory scenario="paginated" theme="dark" />);

  fireEvent.click(screen.getByRole("combobox", { name: "Flow" }));
  fireEvent.click(
    await screen.findByRole("option", { name: "Appointment reminders" }),
  );

  expect(screen.getAllByRole("link", { name: /^open call/i })).toHaveLength(2);
  expect(
    screen.queryByRole("button", { name: "Next page" }),
  ).not.toBeInTheDocument();

  expect(screen.queryByRole("button", { name: "Show all calls" })).not.toBeInTheDocument();
  expect(screen.queryByText("Flow", { exact: true })).not.toBeInTheDocument();
  fireEvent.click(screen.getByRole("combobox", { name: "Flow" }));
  fireEvent.click(await screen.findByRole("option", { name: "All flows" }));
  expect(screen.getAllByRole("link", { name: /^open call/i })).toHaveLength(9);
  expect(
    screen.queryByRole("button", { name: "Next page" }),
  ).not.toBeInTheDocument();
});

test("groups the flow version with call info and finalized duration under time", () => {
  render(<FlowCallsPage state={{ ...populated, calls: [{ ...populated.calls[1], durationMs: 4326000 }] }} />);
  const row = screen.getByRole("link", { name: /open call 018f27a2/i }).closest("li")!;
  expect(within(row).getByRole("group", { name: "Call info" })).toHaveTextContent("v2");
  const duration = within(row).getByText("1h 12m 6s");
  expect(duration.parentElement?.querySelector("time")).not.toBeNull();
});

test("uses the tenant's local calendar day for the displayed instant and tooltip", () => {
  const tenant = { ...populated.tenant, timezone: "America/Los_Angeles" };
  render(<FlowCallsPage state={{ ...populated, tenant }} />);
  const time = document.querySelector('time[datetime="2026-09-17T02:20:00.000Z"]');
  expect(time).toHaveTextContent(/Sep(?:tember)? 16, 2026/i);
  expect(time).toHaveTextContent(/7:20\s*pm/i);
  expect(time?.getAttribute("title")).toMatch(/September 16|Sep 16/i);
});

test("shows the remote number with a labeled direction icon", () => {
  render(<FlowCallsPage state={populated} />);

  const incoming = screen.getByRole("link", { name: /open call 018f27cb/i });
  expect(incoming).toHaveAccessibleName(/incoming call.*\+15550001001/i);
  expect(within(incoming).getByRole("img", { name: "Incoming call" })).toBeVisible();
  expect(within(incoming).getByText("+15550001001")).toBeVisible();

  const outgoing = screen.getByRole("link", { name: /open call 018f27a2/i });
  expect(within(outgoing).getByRole("img", { name: "Outgoing call" })).toBeVisible();
  expect(within(outgoing).getByText("+15550001002")).toBeVisible();

  const web = screen.getByRole("link", { name: /open call 018f2791/i });
  expect(within(web).getByRole("img", { name: "Web call" })).toBeVisible();
  expect(within(web).getByText("Web call")).toBeVisible();
});

test("groups flow and copyable ID in Call Info, separate from the caller", async () => {
  render(<FlowCallsPage state={populated} />);
  const id = populated.calls[0].id;
  const link = screen.getByRole("link", { name: /open call 018f27cb/i });
  const row = link.closest("li")!;
  expect(within(row).getByRole("group", { name: "Call info" })).toContainElement(within(row).getByText("Delivery rescheduling"));
  const identifier = within(row).getByText(id);
  expect(within(row).getByRole("group", { name: "Call info" })).toContainElement(identifier);
  expect(within(row).getByRole("group", { name: "Call info" })).not.toContainElement(within(row).getByText("+15550001001"));
  const copy = within(row).getByRole("button", { name: `Copy call ID ${id}` });
  expect(copy.closest("a")).toBeNull();
  const writeText = vi.fn().mockResolvedValue(undefined);
  const old = Object.getOwnPropertyDescriptor(navigator, "clipboard");
  Object.defineProperty(navigator, "clipboard", { configurable: true, value: { writeText } });
  try {
    fireEvent.click(copy);
    await waitFor(() => expect(copy).toHaveTextContent("Copied"));
    expect(writeText).toHaveBeenCalledWith(id);
  } finally {
    if (old) Object.defineProperty(navigator, "clipboard", old);
    else Reflect.deleteProperty(navigator, "clipboard");
  }
});

test("labels fallback rows without a telephone number accurately", () => {
  render(
    <FlowCallsPage
      state={{
        ...populated,
        calls: [
          {
            id: "web-call",
            flowId: "delivery-rescheduling",
            flowName: "Delivery rescheduling",
            flowRevision: 1,
            state: "ended",
            direction: "web",
            phoneNumber: null,
            createdAt: "2026-09-17T02:20:00.000Z",
          },
          {
            id: "legacy-call",
            flowId: "delivery-rescheduling",
            flowName: null,
            flowRevision: 1,
            state: "ongoing",
            direction: "unknown",
            phoneNumber: null,
            createdAt: "2026-09-17T02:20:00.000Z",
          },
        ],
      }}
    />,
  );

  expect(screen.getByText("Web call")).toBeVisible();
  expect(screen.getByText("Unknown number")).toBeVisible();
  expect(screen.getByRole("img", { name: "Web call" })).toBeVisible();
  expect(screen.getByRole("img", { name: "Unknown call" })).toBeVisible();
});

test("renders call time in the tenant timezone with a localized tooltip", () => {
  const createdAt = "2026-09-17T02:20:00.000Z";
  const { container } = render(
    <FlowCallsPage
      state={{
        ...populated,
        tenant: { ...populated.tenant, timezone: "America/New_York" },
        calls: [
          {
            id: "018f27cb-6f87-7d1c-a61f-8873cb667342",
            flowId: "delivery-rescheduling",
            flowName: "Delivery rescheduling",
            flowRevision: 3,
            state: "ongoing",
            direction: "incoming",
            phoneNumber: "+15550001001",
            createdAt,
          },
        ],
      }}
    />,
  );

  expect(screen.getByText("Time (America/New_York)")).toBeVisible();
  const time = container.querySelector(`time[datetime="${createdAt}"]`);
  expect(time).not.toBeNull();
  // 02:20 UTC is 22:20 the previous day in New York (EDT).
  expect(time).toHaveTextContent("Sep 16, 2026, 10:20pm");
  expect(time?.getAttribute("title")).toMatch(/EDT/);
});

test("keeps a non-UTC day boundary and daylight saving offset in tenant time", () => {
  const winter = "2026-01-17T02:20:00.000Z";
  const { container } = render(
    <FlowCallsPage
      state={{
        ...populated,
        tenant: { ...populated.tenant, timezone: "America/New_York" },
        calls: [
          {
            id: "winter-call",
            flowId: "delivery-rescheduling",
            flowName: "Delivery rescheduling",
            flowRevision: 3,
            state: "ended",
            direction: "outgoing",
            phoneNumber: "+15550001002",
            createdAt: winter,
          },
        ],
      }}
    />,
  );

  const time = container.querySelector(`time[datetime="${winter}"]`);
  expect(time).not.toBeNull();
  // 02:20 UTC is 21:20 the previous day in New York (EST).
  expect(time).toHaveTextContent("Jan 16, 2026, 09:20pm");
  expect(time?.getAttribute("title")).toMatch(/EST/);
});

test("SIP rows identify the remote extension and local account separately",()=>{
  const calls = populated.calls.map((call,i)=>({...call,phoneNumber:i ? null : "1001",localAccountName:"Library",localExtension:"2001"}));
  render(<FlowCallsPage state={{...populated,calls}} />);
  expect(screen.getByText("1001")).toBeVisible();
  expect(screen.getByRole("link",{name:/1001.*To Library · 2001/})).toBeVisible();
  expect(screen.getByText("To Library · 2001")).toBeVisible();
  expect(screen.getByText("From Library · 2001")).toBeVisible();
});
