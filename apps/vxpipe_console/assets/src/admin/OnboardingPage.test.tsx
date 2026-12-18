import { cleanup, fireEvent, render, screen } from "@testing-library/react";
import { afterEach, expect, test, vi } from "vitest";

import { OnboardingPage } from "./OnboardingPage";
import type { OnboardingPageState } from "./onboardingTypes";

afterEach(cleanup);

const readyState: OnboardingPageState = {
  tenant: { status: "ready", key: "demo-tenant", name: "Demo" },
  providers: [
    {
      provider: "deepgram",
      label: "Deepgram",
      services: ["Speech to text", "Text to speech"],
      status: "valid",
      lastValidatedAt: "2026-09-18T04:30:00Z",
    },
    {
      provider: "google",
      label: "Google AI Studio",
      services: ["Language model"],
      status: "valid",
      lastValidatedAt: "2026-09-18T04:31:00Z",
    },
  ],
};

test("shows automatic Demo creation as the first resumable step", () => {
  render(
    <OnboardingPage
      onSelectProviders={vi.fn()}
      onSubmitCredential={vi.fn()}
      state={{ ...readyState, tenant: { status: "creating", name: "Demo" } }}
    />,
  );

  expect(screen.getByRole("heading", { name: "Preparing Demo" })).toBeVisible();
  expect(screen.getByText("Creating the first tenant for this installation…")).toBeVisible();
  expect(screen.queryByRole("button", { name: "Create sample" })).not.toBeInTheDocument();
});

test("shows which services each connected provider covers without test timestamps", () => {
  render(
    <OnboardingPage
      onSelectProviders={vi.fn()}
      onSubmitCredential={vi.fn()}
      state={readyState}
    />,
  );

  expect(screen.getByRole("heading", { name: "Connect your services" })).toBeVisible();
  expect(screen.getByText("Speech to text")).toBeVisible();
  expect(screen.getByText("Text to speech")).toBeVisible();
  expect(screen.getByText("Language model")).toBeVisible();
  expect(screen.queryByText(/Last tested /)).not.toBeInTheDocument();
});

test("submits provider selection", () => {
  const selectProviders = vi.fn();

  render(
    <OnboardingPage
      onSelectProviders={selectProviders}
      onSubmitCredential={vi.fn()}
      state={{ ...readyState, providers: [] }}
    />,
  );

  fireEvent.click(screen.getByRole("checkbox", { name: "Deepgram" }));
  fireEvent.click(screen.getByRole("checkbox", { name: "Google AI Studio" }));
  fireEvent.click(screen.getByRole("button", { name: "Continue with 2 services" }));
  expect(selectProviders).toHaveBeenCalledWith(["deepgram", "google"]);
});

test("keeps a failed provider actionable without claiming it was tested", () => {
  render(
    <OnboardingPage
      onSelectProviders={vi.fn()}
      onSubmitCredential={vi.fn()}
      state={{
        ...readyState,
        providers: [
          {
            provider: "google",
            label: "Google AI Studio",
            services: ["Language model"],
            status: "invalid",
            message: "Google rejected this API key. Check it and try again.",
            lastValidatedAt: null,
          },
        ],
      }}
    />,
  );

  expect(screen.getByRole("alert")).toHaveTextContent("Google rejected this API key");
  expect(screen.queryByText(/Last tested /)).not.toBeInTheDocument();
});

test("offers only the dashboard after service setup", () => {
  render(<OnboardingPage state={readyState} onDashboard={vi.fn()} />);
  const footer = screen.getByRole("contentinfo", { name: "Onboarding actions" });
  expect(footer).toContainElement(screen.getByRole("button", { name: "Go to dashboard" }));
  expect(screen.queryByText("Sample flow")).toBeNull();
  expect(screen.queryByText("Demo AI Receptionist")).toBeNull();
  expect(screen.queryByRole("button", { name: "Create sample" })).toBeNull();
});
