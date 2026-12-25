import { act, cleanup, fireEvent, render, screen, within } from "@testing-library/react";
import { afterEach, expect, test, vi } from "vitest";
import { CallDetailsStory } from "./CallDetailsStory";
import { GuardrailCallDetails } from "./stories/GuardrailCallDetails";

afterEach(cleanup);

test.each(["ended", "loading", "unavailable", "guardrail"] as const)(
  "%s shows the production header with themed story destinations", scenario => {
    render(scenario === "guardrail"
      ? <GuardrailCallDetails scenario="blocked-input" theme="light" />
      : <CallDetailsStory scenario={scenario} theme="light" />);
    const crumbs = within(screen.getByRole("navigation", { name: "Breadcrumb" }));
    const routes = [
      ["Tenants", "tenants-directory", "/admin"],
      ["Demo workspace", "flows-flows", "/admin/tenants/tn_demo_01/flows"],
      ["Delivery rescheduling", "calls-calls", "/admin/tenants/tn_demo_01/calls?flow_id=delivery-rescheduling"],
    ];
    expect(crumbs.getAllByRole("link")).toHaveLength(routes.length);
    for (const [label, story, path] of routes) {
      const link = crumbs.getByRole("link", { name: label });
      const url = new URL(link.getAttribute("href")!, location.href);
      expect(url.searchParams.get("id")).toBe(`vxpipe-console-${story}--populated`);
      expect(url.searchParams.get("args")).toBe("theme:light");
      expect(url.hash).toBe(`#${path}`);
    }
  },
);

test("the recorded example downloads a local sample without calling the tenant API", () => {
  render(<CallDetailsStory scenario="recorded" theme="dark" />);
  const download = screen.getByRole("link", { name: "Download recording" });
  const actions = screen.getByRole("group", { name: "Recording actions" });
  const speed = within(actions).getByRole("combobox", { name: "Playback speed" });
  expect(actions.firstElementChild).toBe(download);
  expect(download.nextElementSibling).toBe(speed);
  expect(download.getAttribute("href")).toMatch(/sample-recording\.mka|^data:audio/);
  expect(download.getAttribute("download")).toMatch(/^call-.+\.mka$/);
});

test("only recorded calls offer playback and a failed preview keeps the download", () => {
  const view = render(<CallDetailsStory scenario="recorded" theme="light" />);
  expect(screen.getByRole("link", { name: "Download recording" })).toBeVisible();
  expect(screen.getByRole("button", { name: "Play recording" })).toBeVisible();
  const audio = screen.getByLabelText("Call recording") as HTMLAudioElement;
  Object.defineProperty(audio, "duration", { value: 65 });
  fireEvent.loadedMetadata(audio);
  expect(screen.getByText("1:05")).toBeVisible();
  fireEvent.change(screen.getByRole("slider", { name: "Seek recording" }), { target: { value: "12" } });
  expect(audio.currentTime).toBe(12);
  fireEvent.error(audio);
  expect(screen.getByText("Playback unavailable")).toBeVisible();
  expect(screen.getByRole("link", { name: "Download recording" })).toBeVisible();
  for (const scenario of ["ended", "recording-unavailable", "ongoing"] as const) {
    view.rerender(<CallDetailsStory scenario={scenario} theme="light" />);
    expect(screen.queryByLabelText("Call recording")).toBeNull();
    expect(screen.queryByRole("button", { name: "Play recording" })).toBeNull();
  }
});

test("playback without a download keeps a disabled action and working speed control", () => {
  render(<CallDetailsStory scenario="recorded" theme="light" downloadAvailable={false} />);
  const actions = within(screen.getByRole("group", { name: "Recording actions" }));
  expect(actions.getByRole("button", { name: "Download recording" })).toBeDisabled();
  expect(screen.queryByRole("link", { name: "Download recording" })).toBeNull();
  const speed = actions.getByRole("combobox", { name: "Playback speed" });
  fireEvent.change(speed, { target: { value: "1.5" } });
  expect((screen.getByLabelText("Call recording") as HTMLAudioElement).playbackRate).toBe(1.5);
});

test("only recorded speech timestamps seek, preserving pause and clearing on playback failure", () => {
  render(<CallDetailsStory scenario="recorded" theme="light" />);
  const audio = screen.getByLabelText("Call recording") as HTMLAudioElement;
  const jumps = () => screen.queryAllByRole("button", { name: /Seek recording to/ });
  expect(jumps()).toHaveLength(0);
  Object.defineProperty(audio, "duration", { value: 10 });
  fireEvent.loadedMetadata(audio);
  expect(jumps()).toHaveLength(2);
  fireEvent.click(screen.getByRole("button", { name: "Seek recording to 0:05" }));
  expect(audio.currentTime).toBe(5);
  fireEvent.click(screen.getByRole("button", { name: "Seek recording to 0:01" }));
  expect(audio.currentTime).toBe(1);
  expect(audio.paused).toBe(true);
  fireEvent.error(audio);
  expect(jumps()).toHaveLength(0);
});

test.each([
  ["recorded-exclusions", "Recorded with exclusions"],
  ["recorded-incomplete", "Incomplete recording"],
] as const)("%s explains coverage without hiding the available audio", (scenario, label) => {
  render(<CallDetailsStory scenario={scenario} theme="light" />);
  const indicator = screen.getByRole("button", { name: label });
  fireEvent.focus(indicator);
  expect(screen.getByText(label)).toBeVisible();
  fireEvent.keyDown(indicator, { key: "Escape" });
  expect(screen.queryByText(label)).toBeNull();
  expect(screen.getByRole("button", { name: "Play recording" })).toBeVisible();
  expect(screen.getByRole("link", { name: "Download recording" })).toBeVisible();
});

test("one control explains coverage and independent history gaps", () => {
  render(<CallDetailsStory scenario="combined-gaps" theme="dark" />);
  fireEvent.click(screen.getByRole("button", { name: /Incomplete recording.*Partial history/ }));
  expect(screen.getByRole("dialog")).toBeVisible();
  expect(screen.getByRole("dialog")).toHaveTextContent(/Some audio is missing.*Some messages or events/);
});

test("the observer story reveals a request, response and reply in order", () => {
  vi.useFakeTimers();
  try {
    render(<CallDetailsStory scenario="data-request-live" replay theme="light" />);
    expect(screen.queryByText(/Your delivery is scheduled/)).toBeNull();
    act(() => vi.advanceTimersByTime(6000));
    expect(screen.getByText(/Data request response/i)).toBeVisible();
    expect(screen.queryByText(/Your delivery is scheduled/)).toBeNull();
    act(() => vi.advanceTimersByTime(2000));
    expect(screen.getByText(/Your delivery is scheduled/)).toBeVisible();
  } finally { vi.useRealTimers(); }
});

test("fallback mode explains delayed updates without hiding the conversation", () => {
  render(<CallDetailsStory scenario="ongoing" reconnecting theme="light" />);
  expect(screen.getByText("Reconnecting · Checking every 10 seconds")).toBeVisible();
  expect(screen.queryByText("Connected")).toBeNull();
  expect(screen.getByText(/reschedule my delivery/)).toBeVisible();
});

test.each([false, true])("observer keeps streaming text without word highlights when reconnecting is %s", reconnecting => {
  render(<CallDetailsStory scenario="ongoing" reconnecting={reconnecting} theme="light" />);
  expect(screen.getByRole("img", { name: "Streaming" })).toBeVisible();
  expect(screen.getByText("Tomorrow morning is available. Would you like me to confirm it?")).toBeVisible();
  const speaking = screen.queryByRole("img", { name: "Assistant is speaking" });
  if (reconnecting) expect(speaking).toBeNull();
  else expect(speaking).toBeVisible();
});
