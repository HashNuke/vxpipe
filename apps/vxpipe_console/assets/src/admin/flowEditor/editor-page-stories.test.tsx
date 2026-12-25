import { HumanDataTab, HumanNoDestinations } from "./KeypadActions.stories";
import type { FlowCanvasProps } from "./flow-canvas";
import catalog from "./VoiceCatalogEditor.stories";
import { cleanup, fireEvent, render, screen } from "@testing-library/react";
import { afterEach, expect, test, vi } from "vitest";
import editor from "./flow_editor.stories";
import { NavigationEditor } from "../navigation/NavigationEditor";

vi.mock("./flow-canvas", () => ({ FlowCanvas: ({ onSelectNode }: FlowCanvasProps) => <button onClick={() => onSelectNode("specialist")}>Front desk</button> }));
afterEach(() => { cleanup(); vi.unstubAllGlobals(); });

test.each([undefined, "loading", "flow-error", "catalog-error"] as const)("editor back link keeps tenant and theme for %s", pageStatus => {
  render(<editor.component scenario="default" theme="light" pageStatus={pageStatus} />);
  const link = screen.getByRole("link", { name: "Back to flows" });
  const href = new URL(link.getAttribute("href")!, location.href);
  expect(href.searchParams.get("id")).toBe("vxpipe-console-flows-flows--populated");
  expect(href.searchParams.get("args")).toBe("theme:light");
  expect(href.hash).toBe("#/admin/tenants/tn_demo_01/flows");
});

test("journey editor uses the Console back action within the tenant", () => {
  const navigate = vi.fn();
  render(<NavigationEditor theme="dark" backPath="/t/acme/flows" onNavigate={navigate} />);
  fireEvent.click(screen.getByRole("link", { name: "Back to flows" }));
  expect(navigate).toHaveBeenCalledWith("/t/acme/flows");
});

test("the voice catalog route can return to a real flow directory while loading and ready", async () => {
  const assign = vi.fn();
  vi.stubGlobal("location", { ...window.location, assign });
  for (const state of ["loading", "ready"]) {
    const view = render(<catalog.component />);
    if (state === "ready") await screen.findByRole("button", { name: "Edit flow name" });
    fireEvent.click(screen.getByRole("link", { name: "Back to flows" }));
    expect(assign).toHaveBeenCalledWith(expect.stringContaining("vxpipe-console-flows-flows--populated"));
    view.unmount();
    assign.mockClear();
  }
});

test("approved departure unmounts the dirty editor before changing documents", () => {
  const assign = vi.fn(() => window.dispatchEvent(new Event("beforeunload", { cancelable: true })));
  vi.stubGlobal("location", { ...window.location, assign });
  render(<editor.component scenario="default" theme="light" />);
  const click = (name: string) => fireEvent.click(screen.getByRole("button", { name }));
  click("Edit flow name");
  fireEvent.change(screen.getByRole("textbox", { name: "Flow name" }), { target: { value: "Renamed" } });
  click("Save name");
  expect(window.dispatchEvent(new Event("beforeunload", { cancelable: true }))).toBe(false);
  fireEvent.click(screen.getByRole("link", { name: "Back to flows" }));
  expect(assign).not.toHaveBeenCalled();
  click("Leave page");
  expect(assign).toHaveReturnedWith(true);
});

test.each(["standalone", "journey"])("%s editor offers incoming connections without SIP accounts", async host => {
  render(host === "standalone"
    ? <editor.component scenario="default" theme="light" />
    : <NavigationEditor theme="dark" backPath="/t/acme/flows" onNavigate={vi.fn()} />);
  fireEvent.click(screen.getByRole("button", { name: "Call settings" }));
  expect(await screen.findByRole("combobox", { name: "Incoming connection" })).toHaveTextContent("WebRTC");
});

test("the human-only keypad story does not change the handler for other stories", () => {
  expect(HumanNoDestinations.args?.initialDocument?.flowDefinition.incoming_call?.handled_by).toBe("specialist");
  expect(HumanDataTab.args?.initialDocument?.flowDefinition.incoming_call?.handled_by).toBe("intake");
});

test("front desk shows its configured transfer provider", async () => {
  render(<editor.component scenario="default" theme="light" {...HumanDataTab.args} />);
  fireEvent.click(screen.getByRole("button", { name: "Front desk" }));
  expect(await screen.findByRole("combobox", { name: "Transfer connection" })).toHaveTextContent("Telnyx");
});

test("historical editor links to the current editable story in the same theme", () => {
  render(<editor.component scenario="historical" theme="light" />);
  const link = screen.getByRole("link", { name: "Continue editing latest revision" });
  const href = new URL(link.getAttribute("href")!, location.href);
  expect(href.searchParams.get("id")).toBe("vxpipe-console-flow-editor-page--default");
  expect(href.searchParams.get("args")).toBe("theme:light");
  expect(screen.getByRole("button", { name: "Publish" })).toBeDisabled();
});

test.each(["loading", "ready"])("modified back clicks leave the %s voice catalog open", async state => {
  const assign = vi.fn();
  const open = vi.fn();
  vi.stubGlobal("open", open);
  vi.stubGlobal("location", { ...window.location, assign });
  render(<catalog.component />);
  if (state === "ready") await screen.findByRole("button", { name: "Edit flow name" });
  fireEvent.click(screen.getByRole("link", { name: "Back to flows" }), { ctrlKey: true });
  expect(assign).not.toHaveBeenCalled();
  const link = new URL(open.mock.calls[0][0], window.location.href);
  expect(link.searchParams.get("id")).toBe("vxpipe-console-flows-flows--populated");
  expect(link.hash).toBe("#/admin/tenants/demo/flows");
  fireEvent(screen.getByRole("link", { name: "Back to flows" }), new MouseEvent("auxclick", { bubbles: true, cancelable: true, button: 1 }));
  expect(open).toHaveBeenCalledTimes(2);
  const back = screen.getByRole("link", { name: "Back to flows" });
  fireEvent.contextMenu(back);
  expect(back.getAttribute("href")).toBe(open.mock.calls[0][0]);
});

test("the Mistral preview opens even when a previous session saved the old envelope", async () => {
  const key = "storybook-mistral-reception-draft";
  sessionStorage.setItem(key, JSON.stringify({ source: {}, flow_id: "reception" }));
  try {
    render(<catalog.component mistral />);
    expect(await screen.findByRole("heading", { name: "Reception voice settings" })).toBeVisible();
  } finally {
    sessionStorage.removeItem(key);
  }
});
