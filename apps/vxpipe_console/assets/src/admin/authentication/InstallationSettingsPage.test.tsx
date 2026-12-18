import { cleanup, fireEvent, render, screen, waitFor, within } from "@testing-library/react";
import { afterEach, expect, test, vi } from "vitest";
import { InstallationSettingsPage } from "./InstallationSettingsPage";
import { InstallationSettingsView } from "./InstallationSettingsView";
import type { DiagnosticsSettings } from "./authenticationApi";

afterEach(cleanup);

const savedDiagnostics: DiagnosticsSettings = { enabled: false, morse_provider_enabled: false, revision: 0 };

type PageProps = Parameters<typeof InstallationSettingsPage>[0];

function pageProps(overrides: Partial<PageProps> = {}): PageProps {
  return {
    roleKind: "superadmin",
    publicUrl: "https://old.example.test",
    installationRevision: 0,
    diagnostics: savedDiagnostics,
    diagnosticsState: "ready",
    onSave: vi.fn().mockResolvedValue({}),
    ...overrides,
  };
}

function renderPage(overrides: Partial<PageProps> = {}) {
  return render(<InstallationSettingsPage {...pageProps(overrides)} />);
}

test("renders MorseCode opt-in below benchmarking and above the shared save", () => {
  renderPage();
  const benchmark = screen.getByRole("checkbox", { name: "Benchmark using Silero VAD" });
  const morse = screen.getByRole("checkbox", { name: "Enable MorseCode provider" });
  expect(benchmark.compareDocumentPosition(morse) & Node.DOCUMENT_POSITION_FOLLOWING).toBeTruthy();
  const save = screen.getByRole("button", { name: "Save changes" });
  expect(morse.compareDocumentPosition(save) & Node.DOCUMENT_POSITION_FOLLOWING).toBeTruthy();
  expect(benchmark).not.toBeChecked();
  expect(morse).not.toBeChecked();
});

test("defers both checkbox edits until the shared save", async () => {
  const onSave = vi.fn().mockResolvedValue({
    diagnostics: { enabled: true, morse_provider_enabled: true, revision: 1 },
  });
  renderPage({ onSave });
  fireEvent.click(screen.getByRole("checkbox", { name: "Benchmark using Silero VAD" }));
  fireEvent.click(screen.getByRole("checkbox", { name: "Enable MorseCode provider" }));
  expect(onSave).not.toHaveBeenCalled();
  expect(screen.getByRole("checkbox", { name: "Benchmark using Silero VAD" })).toBeChecked();
  expect(screen.getByRole("checkbox", { name: "Enable MorseCode provider" })).toBeChecked();
  fireEvent.click(screen.getByRole("button", { name: "Save changes" }));
  await waitFor(() => expect(onSave).toHaveBeenCalledTimes(1));
  expect(onSave).toHaveBeenCalledWith({
    publicUrl: "https://old.example.test",
    enabled: true,
    morseProviderEnabled: true,
  });
  await screen.findByText("Diagnostics setting saved.");
});

test("changing the URL requires confirmation and preserves the draft after a failed save", async () => {
  const save = vi.fn().mockResolvedValueOnce({ urlError: "Could not save. Try again." }).mockResolvedValue({});
  renderPage({ onSave: save });
  expect(screen.getByRole("button", { name: "Save changes" })).toBeDisabled();
  fireEvent.change(screen.getByLabelText("Vxpipe URL"), { target: { value: "https://new.example.test/admin/setup" } });
  fireEvent.click(screen.getByRole("button", { name: "Save changes" }));
  let dialog = screen.getByRole("dialog", { name: "Change Vxpipe URL?" });
  expect(within(dialog).getByText("https://old.example.test")).toBeVisible();
  expect(within(dialog).getByText("https://new.example.test")).toBeVisible();
  expect(save).not.toHaveBeenCalled();
  fireEvent.click(within(dialog).getByRole("button", { name: "Cancel" }));
  expect(screen.queryByRole("dialog")).not.toBeInTheDocument();
  expect(screen.getByLabelText("Vxpipe URL")).toHaveValue("https://new.example.test/admin/setup");
  fireEvent.click(screen.getByRole("button", { name: "Save changes" }));
  dialog = screen.getByRole("dialog");
  fireEvent.click(within(dialog).getByRole("button", { name: "Change URL" }));
  await waitFor(() => expect(screen.getByRole("alert")).toHaveTextContent("Could not save"));
  expect(screen.getByLabelText("Vxpipe URL")).toHaveValue("https://new.example.test/admin/setup");
  fireEvent.click(within(dialog).getByRole("button", { name: "Change URL" }));
  await waitFor(() => expect(screen.queryByRole("dialog")).not.toBeInTheDocument());
  expect(save).toHaveBeenLastCalledWith({
    publicUrl: "https://new.example.test",
    enabled: false,
    morseProviderEnabled: false,
  });
  expect(screen.getByRole("status")).toHaveTextContent("Vxpipe URL updated");
});

test("conflicts disable saving until diagnostics are reloaded", async () => {
  const onSave = vi.fn().mockResolvedValue({
    diagnosticsError: "This setting changed elsewhere. Reload before saving again.",
    needsDiagnosticsReload: true,
  });
  const onReloadDiagnostics = vi.fn();
  renderPage({
    onSave,
    onReloadDiagnostics,
    diagnostics: { enabled: true, morse_provider_enabled: false, revision: 4 },
  });
  fireEvent.click(screen.getByRole("checkbox", { name: "Enable MorseCode provider" }));
  fireEvent.click(screen.getByRole("button", { name: "Save changes" }));
  await screen.findByRole("alert");
  expect(screen.getByRole("alert")).toHaveTextContent("changed elsewhere");
  expect(screen.getByRole("checkbox", { name: "Benchmark using Silero VAD" })).toBeDisabled();
  expect(screen.getByRole("button", { name: "Save changes" })).toBeDisabled();
  fireEvent.click(screen.getByRole("button", { name: "Reload diagnostics settings" }));
  expect(onReloadDiagnostics).toHaveBeenCalled();
});

test("a lost save response offers reconciliation instead of claiming the setting did not change", async () => {
  const onSave = vi.fn().mockResolvedValue({
    diagnosticsError: "Could not confirm this change. Reload diagnostics settings to check the saved value.",
    needsDiagnosticsReload: true,
  });
  renderPage({ onSave });
  fireEvent.click(screen.getByRole("checkbox", { name: "Benchmark using Silero VAD" }));
  fireEvent.click(screen.getByRole("button", { name: "Save changes" }));
  const alert = await screen.findByRole("alert");
  expect(alert).not.toHaveTextContent("Your saved setting has not changed");
  expect(alert).toHaveTextContent("Reload diagnostics settings to check the saved value");
});

test("partial saves report the failed part while keeping the confirmed part", async () => {
  const onSave = vi.fn().mockResolvedValue({
    installation: { public_url: "https://new.example.test", revision: 1 },
    diagnosticsError: "Could not confirm this change. Reload diagnostics settings to check the saved value.",
    needsDiagnosticsReload: true,
  });
  renderPage({ onSave });
  fireEvent.change(screen.getByLabelText("Vxpipe URL"), { target: { value: "https://new.example.test" } });
  fireEvent.click(screen.getByRole("checkbox", { name: "Enable MorseCode provider" }));
  fireEvent.click(screen.getByRole("button", { name: "Save changes" }));
  const dialog = await screen.findByRole("dialog");
  fireEvent.click(within(dialog).getByRole("button", { name: "Change URL" }));
  await screen.findByRole("alert");
  expect(screen.getByRole("status")).toHaveTextContent("Vxpipe URL updated");
  expect(screen.getByRole("alert")).toHaveTextContent("Reload diagnostics settings to check the saved value");
});

test("admins save diagnostics without the superadmin URL controls", () => {
  renderPage({ roleKind: "admin", publicUrl: "https://private.example.test", onSave: vi.fn() });
  expect(screen.getByRole("heading", { name: "Diagnostics" })).toBeVisible();
  expect(screen.getByRole("checkbox", { name: "Benchmark using Silero VAD" })).toBeVisible();
  expect(screen.getByRole("checkbox", { name: "Enable MorseCode provider" })).toBeVisible();
  expect(screen.getByRole("button", { name: "Save changes" })).toBeVisible();
  expect(screen.queryByLabelText("Vxpipe URL")).not.toBeInTheDocument();
  expect(screen.queryByText("https://private.example.test")).not.toBeInTheDocument();
});

test.each([null] as const)("%s cannot access installation settings", roleKind => {
  renderPage({ roleKind, publicUrl: "https://calls.example.test" });
  expect(screen.getByRole("heading", { name: "Access unavailable" })).toBeVisible();
  expect(screen.queryByLabelText("Vxpipe URL")).not.toBeInTheDocument();
});

test("invalid edits and a normalized unchanged URL never trigger a save", () => {
  const save = vi.fn();
  renderPage({ publicUrl: "https://calls.example.test", onSave: save });
  fireEvent.change(screen.getByLabelText("Vxpipe URL"), { target: { value: "http://calls.example.test" } });
  fireEvent.click(screen.getByRole("button", { name: "Save changes" }));
  expect(screen.getByRole("alert")).toHaveTextContent("HTTPS");
  fireEvent.change(screen.getByLabelText("Vxpipe URL"), { target: { value: "https://calls.example.test/" } });
  fireEvent.click(screen.getByRole("button", { name: "Save changes" }));
  expect(screen.queryByRole("dialog")).not.toBeInTheDocument();
  expect(save).not.toHaveBeenCalled();
});

test("the installation display renders a diagnostics-only draft without a role or URL", () => {
  const onDiagnostics = vi.fn();
  render(<InstallationSettingsView
    state="ready" diagnosticsState="ready" enabledDraft={false} morseDraft={false}
    onDiagnostics={onDiagnostics} onSubmit={vi.fn()} pending={false} needsReload={false}
    saveDisabled dismissDiagnosticsNotice={vi.fn()}
  />);
  expect(screen.queryByLabelText("Vxpipe URL")).toBeNull();
  fireEvent.click(screen.getByRole("checkbox", { name: "Enable MorseCode provider" }));
  expect(onDiagnostics).toHaveBeenCalledWith({ enabled: false, morseProviderEnabled: true });
});
