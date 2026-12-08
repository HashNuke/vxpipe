import { cleanup, fireEvent, render, screen, waitFor, within } from "@testing-library/react";
import { afterEach, expect, test, vi } from "vitest";
import { InstallationSettingsPage } from "./InstallationSettingsPage";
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

test("a URL edit stays saveable while diagnostics are unavailable", async () => {
  const onSave = vi.fn().mockResolvedValue({
    installation: { public_url: "https://new.example.test", revision: 1 },
  });
  renderPage({ diagnostics: undefined, diagnosticsState: "unavailable", onSave });
  fireEvent.change(screen.getByLabelText("Vxpipe URL"), { target: { value: "https://new.example.test" } });
  const save = screen.getByRole("button", { name: "Save changes" });
  expect(save).toBeEnabled();
  fireEvent.click(save);
  const dialog = await screen.findByRole("dialog", { name: "Change Vxpipe URL?" });
  fireEvent.click(within(dialog).getByRole("button", { name: "Change URL" }));
  await waitFor(() => expect(onSave).toHaveBeenCalledTimes(1));
  await screen.findByText("Vxpipe URL updated.");
  expect(screen.queryByRole("dialog")).not.toBeInTheDocument();
});

test("a diagnostics edit stays saveable while installation settings are loading", async () => {
  const onSave = vi.fn().mockResolvedValue({
    diagnostics: { enabled: true, morse_provider_enabled: false, revision: 1 },
  });
  renderPage({ state: "loading", onSave });
  expect(screen.queryByLabelText("Vxpipe URL")).not.toBeInTheDocument();
  fireEvent.click(screen.getByRole("checkbox", { name: "Benchmark using Silero VAD" }));
  const save = screen.getByRole("button", { name: "Save changes" });
  expect(save).toBeEnabled();
  fireEvent.click(save);
  await waitFor(() => expect(onSave).toHaveBeenCalledTimes(1));
  await screen.findByText("Diagnostics setting saved.");
});

test("a diagnostics edit saves without a URL error when no URL is configured yet", async () => {
  const onSave = vi.fn().mockResolvedValue({
    diagnostics: { enabled: false, morse_provider_enabled: true, revision: 1 },
  });
  renderPage({ publicUrl: "", onSave });
  fireEvent.click(screen.getByRole("checkbox", { name: "Enable MorseCode provider" }));
  const save = screen.getByRole("button", { name: "Save changes" });
  expect(save).toBeEnabled();
  fireEvent.click(save);
  await waitFor(() => expect(onSave).toHaveBeenCalledTimes(1));
  expect(screen.queryByRole("alert")).not.toBeInTheDocument();
  await screen.findByText("Diagnostics setting saved.");
});

test("an invalid URL alone keeps Save enabled and surfaces the validation error", () => {
  const onSave = vi.fn();
  renderPage({ onSave });
  fireEvent.change(screen.getByLabelText("Vxpipe URL"), { target: { value: "http://calls.example.test" } });
  const save = screen.getByRole("button", { name: "Save changes" });
  expect(save).toBeEnabled();
  fireEvent.click(save);
  expect(screen.getByRole("alert")).toHaveTextContent("HTTPS");
  expect(onSave).not.toHaveBeenCalled();
  expect(screen.queryByRole("dialog")).not.toBeInTheDocument();
});

test("the URL confirmation closes once the URL half of a combined save succeeds", async () => {
  const onSave = vi.fn().mockResolvedValue({
    installation: { public_url: "https://new.example.test", revision: 1 },
    diagnosticsError: "Could not confirm this change. Reload diagnostics settings to check the saved value.",
    needsDiagnosticsReload: true,
  });
  const onReloadDiagnostics = vi.fn();
  renderPage({ onSave, onReloadDiagnostics });
  fireEvent.change(screen.getByLabelText("Vxpipe URL"), { target: { value: "https://new.example.test" } });
  fireEvent.click(screen.getByRole("checkbox", { name: "Enable MorseCode provider" }));
  fireEvent.click(screen.getByRole("button", { name: "Save changes" }));
  const dialog = await screen.findByRole("dialog", { name: "Change Vxpipe URL?" });
  fireEvent.click(within(dialog).getByRole("button", { name: "Change URL" }));
  await waitFor(() => expect(onSave).toHaveBeenCalledTimes(1));
  expect(screen.queryByRole("dialog")).not.toBeInTheDocument();
  await screen.findByText("Vxpipe URL updated.");
  const alert = await screen.findByRole("alert");
  expect(alert).toHaveTextContent("Reload diagnostics settings to check the saved value");
  expect(screen.getByRole("button", { name: "Save changes" })).toBeDisabled();
  fireEvent.click(screen.getByRole("button", { name: "Reload diagnostics settings" }));
  expect(onReloadDiagnostics).toHaveBeenCalled();
});
