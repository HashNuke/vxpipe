import { AlertTriangle, ArrowRight, Check, Square, SquareCheck, LoaderCircle } from "lucide-react";
import { useState, type ReactNode } from "react";

import { AdminShell } from "./AdminShell";
import { Button } from "./Button";
import "./onboarding.css";
import type {
  OnboardingCredentialSubmit,
  OnboardingCredentialTest,
  OnboardingPageState,
} from "./onboardingTypes";
import { ServiceCredentialForm } from "./ServiceCredentialForm";
import { ServiceLogo } from "./ServiceLogo";
import type { ServiceProvider } from "./serviceTypes";

const providerOptions: Array<{
  provider: ServiceProvider;
  label: string;
  services: string[];
  description: string;
}> = [
  {
    provider: "deepgram",
    label: "Deepgram",
    services: ["Speech to text", "Text to speech"],
    description: "One API key covers both speech services.",
  },
  {
    provider: "google",
    label: "Google AI Studio",
    services: ["Language model"],
    description: "Use Gemini models through an API key.",
  },
  {
    provider: "zenmux",
    label: "ZenMux",
    services: ["Language model", "Text to speech"],
    description: "ZenMux uses the language of the input text for speech synthesis.",
  },
  {
    provider: "telnyx",
    label: "Telnyx",
    services: ["Telephony"],
    description: "Add calling when you are ready to test phone flows.",
  },
  {
    provider: "twilio",
    label: "Twilio",
    services: ["Telephony"],
    description: "Add calling with an Account SID and Auth Token.",
  },
];

export function OnboardingPage({
  state,
  theme = "dark",
  onInstallSamples,
  onSelectProviders,
  onSubmitCredential,
  onTestCredential,
  onRetry,
  serviceControls,
  onDashboard,
}: {
  state: OnboardingPageState;
  theme?: "dark" | "light";
  onInstallSamples: () => void;
  onSelectProviders?: (providers: ServiceProvider[]) => void;
  onSubmitCredential?: OnboardingCredentialSubmit;
  onTestCredential?: OnboardingCredentialTest;
  onRetry?: () => void;
  serviceControls?: ReactNode;
  onDashboard?: () => Promise<void>;
}) {
  const [selectedProviders, setSelectedProviders] = useState<ServiceProvider[]>(
    [],
  );
  const [leaving, setLeaving] = useState(false);
  const [exitFailed, setExitFailed] = useState(false);
  const tenantReady = state.tenant.status === "ready";
  const providersValid = serviceControls
    ? state.samples.status !== "blocked"
    : state.providers.length > 0 &&
      state.providers.every((provider) => provider.status === "valid");

  return (
    <AdminShell breadcrumbs={[{ label: "Getting started" }]} theme={theme}>
      <div className="onboarding-page">
      <main className="onboarding-scroll" aria-label="Onboarding setup" tabIndex={0}>
        <div className="onboarding-inner">
        <header className="mb-6 max-w-[70ch]">
          <h1 className="text-2xl font-bold tracking-[-0.03em]">Set up your first call</h1>
        </header>

        <ol
          aria-label="Setup progress"
          className="mb-6 grid border-y border-[var(--admin-line)] sm:grid-cols-3 sm:divide-x sm:divide-[var(--admin-line)]"
        >
          <ProgressStep
            complete={tenantReady}
            label="Demo tenant"
            value={tenantReady ? "Ready" : "Creating"}
          />
          <ProgressStep
            complete={providersValid}
            label="Services"
            value={providersValid ? "Connected" : tenantReady ? "Next" : "Waiting"}
          />
          <ProgressStep
            complete={state.samples.status === "complete"}
            label="Sample flow"
            value={
              state.samples.status === "complete"
                ? "Loaded"
                : providersValid
                  ? "Optional"
                  : "Waiting"
            }
          />
        </ol>

        <div className="overflow-hidden rounded-sm border border-[var(--admin-line)] bg-[var(--admin-panel)]">
          <TenantSection tenant={state.tenant} onRetry={onRetry} />

          {tenantReady ? (
            <section aria-labelledby="services-heading" className="border-t border-[var(--admin-line)] p-4 sm:p-6">
              <div className="mb-5 max-w-[70ch]">
                <h2 className="text-lg font-bold" id="services-heading">Connect your services</h2>
              </div>
              {serviceControls ?? (
                state.providers.length === 0 && onSelectProviders ? (
                <ProviderSelection
                  onChange={setSelectedProviders}
                  onContinue={() => onSelectProviders(selectedProviders)}
                  selected={selectedProviders}
                />
              ) : (
                <div className="divide-y divide-[var(--admin-row-line)] border-y border-[var(--admin-line)]">
                  {state.providers.map((provider) => (
                    <ProviderSetup
                      key={provider.provider}
                      onSubmit={onSubmitCredential}
                      onTest={onTestCredential}
                      provider={provider}
                    />
                  ))}
                </div>
              ))}
            </section>
          ) : null}

        </div>
        </div>
      </main>
      {tenantReady && <footer className="onboarding-footer" aria-label="Onboarding actions">
        <div className="onboarding-footer-inner">
        <SampleSection capabilities={state.capabilities} onInstall={onInstallSamples} samples={state.samples} />
        {onDashboard && <div className="onboarding-dashboard">
          {exitFailed && <p role="alert">Could not finish onboarding. Try again.</p>}
          <Button variant="primary" disabled={leaving} onClick={async () => {
            setLeaving(true);
            setExitFailed(false);
            try { await onDashboard(); } catch { setExitFailed(true); } finally { setLeaving(false); }
          }}>{leaving ? "Opening dashboard…" : "Go to dashboard"}<ArrowRight size={16} aria-hidden /></Button>
        </div>}
        </div>
      </footer>}
      </div>
    </AdminShell>
  );
}

function ProgressStep({
  complete,
  label,
  value,
}: {
  complete: boolean;
  label: string;
  value: string;
}) {
  return (
    <li className="flex items-center gap-3 px-4 py-3">
      <span
        className={`flex size-6 shrink-0 items-center justify-center rounded-full border ${complete ? "border-[var(--admin-green)] text-[var(--admin-green)]" : "border-[var(--admin-line)] text-[var(--admin-muted)]"}`}
      >
        {complete ? (
          <Check aria-hidden="true" size={14} />
        ) : (
          <span aria-hidden="true" className="size-1.5 rounded-full bg-current" />
        )}
      </span>
      <span className="min-w-0">
        <span className="block font-mono text-xs font-bold uppercase tracking-[0.05em]">{label}</span>
        <span className="block text-xs text-[var(--admin-muted)]">{value}</span>
      </span>
    </li>
  );
}

function TenantSection({
  tenant,
  onRetry,
}: {
  tenant: OnboardingPageState["tenant"];
  onRetry?: () => void;
}) {
  if (tenant.status === "creating") {
    return (
      <section aria-labelledby="tenant-heading" className="p-4 sm:p-6">
        <div className="flex items-start gap-3">
          <LoaderCircle
            aria-hidden="true"
            className="mt-0.5 animate-spin text-[var(--admin-muted)] motion-reduce:animate-none"
            size={20}
          />
          <div>
            <h2 className="text-lg font-bold" id="tenant-heading">Preparing Demo</h2>
            <p className="mt-1 text-sm text-[var(--admin-muted)]">
              Creating the first tenant for this installation…
            </p>
          </div>
        </div>
      </section>
    );
  }

  if (tenant.status === "unavailable") {
    return (
      <section aria-labelledby="tenant-heading" className="p-4 sm:p-6">
        <div className="flex items-start gap-3" role="alert">
          <AlertTriangle aria-hidden="true" className="mt-0.5 text-[var(--admin-red)]" size={20} />
          <div>
            <h2 className="text-lg font-bold" id="tenant-heading">
              Demo tenant could not be prepared
            </h2>
            <p className="mt-1 text-sm text-[var(--admin-muted)]">
              {tenant.message}
            </p>
            {onRetry ? (
              <Button className="mt-4" onClick={onRetry}>
                Retry setup
              </Button>
            ) : null}
          </div>
        </div>
      </section>
    );
  }

  return (
    <section
      aria-labelledby="tenant-heading"
      className="p-4 sm:p-6"
    >
      <div>
        <h2 className="text-lg font-bold" id="tenant-heading">
          We created a demo tenant
        </h2>
        <p className="mt-1 text-sm text-[var(--admin-muted)]">
          Tenants are used to organize workflows, integrations and calls. You can rename this tenant or create more later.
        </p>
      </div>
    </section>
  );
}

function ProviderSelection({
  selected,
  onChange,
  onContinue,
}: {
  selected: ServiceProvider[];
  onChange: (providers: ServiceProvider[]) => void;
  onContinue: () => void;
}) {
  return (
    <div>
      <fieldset className="grid gap-2 sm:grid-cols-2">
        <legend className="sr-only">Services to configure</legend>
        {providerOptions.map((option) => {
          const checked = selected.includes(option.provider);
          return (
            <label
              className="flex cursor-pointer gap-3 rounded-sm border border-[var(--admin-line)] bg-[var(--admin-panel)] p-4 transition-colors hover:bg-[var(--admin-soft)]"
              key={option.provider}
            >
              <input
                aria-label={option.label}
                checked={checked}
                className="mt-2 size-4 accent-[var(--admin-green)]"
                onChange={() =>
                  onChange(
                    checked
                      ? selected.filter((provider) => provider !== option.provider)
                      : [...selected, option.provider],
                  )
                }
                type="checkbox"
              />
              <ServiceLogo name={option.label} provider={option.provider} />
              <span className="min-w-0">
                <span className="block text-sm font-semibold">{option.label}</span>
                <span className="mt-0.5 flex flex-wrap gap-x-2 text-xs text-[var(--admin-muted)]">
                  {option.services.map((service) => (
                    <span key={service}>{service}</span>
                  ))}
                </span>
                <span className="mt-2 block text-sm leading-5 text-[var(--admin-muted)]">
                  {option.description}
                </span>
              </span>
            </label>
          );
        })}
      </fieldset>
      <div className="mt-4 flex justify-end">
        <Button disabled={selected.length === 0} onClick={onContinue}>
          {selected.length === 0
            ? "Choose services"
            : `Continue with ${selected.length} ${selected.length === 1 ? "service" : "services"}`}
        </Button>
      </div>
    </div>
  );
}

function ProviderSetup({
  provider,
  onSubmit,
  onTest,
}: {
  provider: OnboardingPageState["providers"][number];
  onSubmit?: OnboardingCredentialSubmit;
  onTest?: OnboardingCredentialTest;
}) {
  return (
    <div className="grid gap-4 py-5 first:pt-0 last:pb-0 sm:grid-cols-[minmax(0,1fr)_minmax(280px,0.8fr)]">
      <div className="flex items-start gap-3">
        <ServiceLogo name={provider.label} provider={provider.provider} />
        <div>
          <h3 className="text-sm font-semibold">{provider.label}</h3>
          <p className="mt-1 flex flex-wrap gap-x-2 text-xs text-[var(--admin-muted)]">
            {provider.services.map((service) => (
              <span key={service}>{service}</span>
            ))}
          </p>
          {provider.status === "validating" ? (
            <p className="mt-2 text-sm text-[var(--admin-muted)]">
              Testing credentials with {provider.label}…
            </p>
          ) : null}
          {provider.status === "unavailable" && provider.message ? (
            <p className="mt-2 text-sm text-[var(--admin-red)]" role="alert">
              {provider.message}
            </p>
          ) : null}
        </div>
      </div>
      {onSubmit &&
      (provider.status === "needs_credentials" ||
        provider.status === "invalid") ? (
        <ServiceCredentialForm
          initialProvider={provider.provider}
          message={provider.status === "invalid" ? provider.message : undefined}
          onCancel={() => undefined}
          onSubmit={onSubmit}
          onTest={onTest}
          providerLocked
          showCancel={false}
          status={provider.status === "invalid" ? "error" : "idle"}
          submitLabel="Save"
        />
      ) : null}
    </div>
  );
}

const pipelineRequirements = [
  ["llm", "LLM"], ["tts", "Text-to-Speech"], ["stt", "Speech-to-Text"],
] as const;

function Requirement({ label, connected }: { label: string; connected: boolean }) {
  const Icon = connected ? SquareCheck : Square;
  return <span className="onboarding-requirement" role="img" aria-label={`${label}: ${connected ? "connected" : "missing"}`}>
    <Icon size={14} aria-hidden className={connected ? "requirement-met" : undefined} />{label}
  </span>;
}

function SampleSection({
  capabilities,
  samples,
  onInstall,
}: {
  capabilities: OnboardingPageState["capabilities"];
  samples: OnboardingPageState["samples"];
  onInstall: () => void;
}) {
  const [sample] = samples.items;
  if (!sample) return null;
  return (
    <article aria-labelledby="sample-title" className="onboarding-flow-card">
      <div className="onboarding-flow-heading">
        <h2 id="sample-title">{sample.name}</h2>
        {samples.status === "complete" ? <span role="status">Flow created</span> :
          <Button className="onboarding-create" disabled={samples.status === "blocked" || samples.status === "loading"} onClick={onInstall}>
            {samples.status === "loading" ? "Creating…" : "Create sample"}
          </Button>}
      </div>
      <p className="onboarding-requirements" aria-live="polite">
        <span className="onboarding-requirement-group">
          This requires <Requirement label="Speech-to-Speech" connected={capabilities.includes("s2s")} />
        </span>
        <span className="onboarding-requirement-group">
          <span className="onboarding-or">or</span>
          {pipelineRequirements.map(([key, label]) =>
            <Requirement key={key} label={label} connected={capabilities.includes(key)} />)}
        </span>
      </p>
      {samples.status === "error" && <p role="alert">{samples.message}</p>}
    </article>
  );
}
