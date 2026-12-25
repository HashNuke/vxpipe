import { PlatformMcpSetup } from "./PlatformMcpSetup";
import { AlertTriangle, ArrowRight, Check, LoaderCircle } from "lucide-react";
import { useEffect, useRef, useState, type ReactNode } from "react";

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
  onSelectProviders,
  onSubmitCredential,
  onTestCredential,
  onRetry,
  serviceControls,
  onDashboard,
  mcpEndpoint,
}: {
  state: OnboardingPageState;
  theme?: "dark" | "light";
  onSelectProviders?: (providers: ServiceProvider[]) => void;
  onSubmitCredential?: OnboardingCredentialSubmit;
  onTestCredential?: OnboardingCredentialTest;
  onRetry?: () => void;
  serviceControls?: ReactNode;
  mcpEndpoint?: string;
  onDashboard?: () => Promise<void>;
}) {
  const [selectedProviders, setSelectedProviders] = useState<ServiceProvider[]>(
    [],
  );
  const [leaving, setLeaving] = useState(false);
  const [exitFailed, setExitFailed] = useState(false);
  const tenantReady = state.tenant.status === "ready";
  const [mcpSelected, setMcpSelected] = useState(false);
  const activeEndpoint = tenantReady && mcpSelected ? mcpEndpoint : undefined;
  const scrollArea = useRef<HTMLElement>(null);
  const mcpHeading = useRef<HTMLHeadingElement>(null);
  const connectButton = useRef<HTMLButtonElement>(null);
  const returning = useRef(false);
  const providersValid = serviceControls
    ? state.servicesReady === true
    : state.providers.length > 0 &&
      state.providers.every((provider) => provider.status === "valid");

  useEffect(() => {
    if (activeEndpoint) mcpHeading.current?.focus({ preventScroll: true });
    if (returning.current) {
      connectButton.current?.focus({ preventScroll: true });
      returning.current = false;
    }
  }, [activeEndpoint]);

  function showMcp() {
    if (scrollArea.current) scrollArea.current.scrollTop = 0;
    setMcpSelected(true);
  }

  function backToServices() {
    setMcpSelected(false);
    if (scrollArea.current) scrollArea.current.scrollTop = 0;
    returning.current = true;
  }

  return (
    <AdminShell breadcrumbs={[{ label: "Getting started" }]} theme={theme}>
      <div className="onboarding-page">
      <main ref={scrollArea} className="onboarding-scroll" aria-label="Onboarding setup" tabIndex={0}>
        <div className="onboarding-inner">
        <header className="mb-6 max-w-[70ch]">
          <h1 ref={mcpHeading} tabIndex={activeEndpoint ? -1 : undefined} className="text-2xl font-bold tracking-[-0.03em]">
            {activeEndpoint ? "Use a coding agent with Platform MCP" : "Set up your first call"}
          </h1>
        </header>

        <ol
          aria-label="Setup progress"
          className={`mb-6 grid border-y border-[var(--admin-line)] sm:divide-x sm:divide-[var(--admin-line)] ${mcpEndpoint ? "sm:grid-cols-3" : "sm:grid-cols-2"}`}
        >
          <ProgressStep
            complete={tenantReady}
            label={state.namedTenant ? "Tenant" : "Demo tenant"}
            value={tenantReady ? "Ready" : state.namedTenant ? "Loading" : "Creating"}
          />
          <ProgressStep
            complete={providersValid}
            label="Services"
            current={!!mcpEndpoint && tenantReady && !activeEndpoint}
            onSelect={activeEndpoint ? backToServices : undefined}
            disabled={leaving}
            value={providersValid ? "Connected" : activeEndpoint ? "Back to services" : !tenantReady ? "Waiting" : mcpEndpoint ? "Optional" : "Next"}
          />
          {mcpEndpoint && (
            <ProgressStep
              complete={false}
              label="Platform MCP"
              current={!!activeEndpoint}
              onSelect={tenantReady && !activeEndpoint ? showMcp : undefined}
              disabled={leaving}
              value={activeEndpoint ? "Current step · Optional" : "Optional"}
            />
          )}
        </ol>

        <div className="overflow-hidden rounded-sm border border-[var(--admin-line)] bg-[var(--admin-panel)]">
          <div hidden={!!activeEndpoint}>
            <TenantSection namedTenant={state.namedTenant} tenant={state.tenant} onRetry={onRetry} />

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
          {activeEndpoint && <PlatformMcpSetup endpoint={activeEndpoint} />}
        </div>
        </div>
      </main>
      {tenantReady && onDashboard && <footer className="onboarding-footer" aria-label="Onboarding actions">
        <div className="onboarding-footer-inner">
          {activeEndpoint && <Button disabled={leaving} onClick={backToServices}>Back to services</Button>}
          <div className={mcpEndpoint ? "ml-auto max-[760px]:w-full" : "onboarding-dashboard"}>
            {mcpEndpoint && !activeEndpoint ? (
              <Button ref={connectButton} className="max-[760px]:w-full" variant="primary" onClick={showMcp}>Connect MCP<ArrowRight size={16} aria-hidden /></Button>
            ) : (
              <>
                {exitFailed && <p role="alert">Could not finish onboarding. Try again.</p>}
                <Button className={mcpEndpoint ? "max-[760px]:w-full" : undefined} variant="primary" disabled={leaving} onClick={async () => {
                  setLeaving(true);
                  setExitFailed(false);
                  try { await onDashboard(); } catch { setExitFailed(true); } finally { setLeaving(false); }
                }}>{leaving ? "Opening dashboard…" : "Go to dashboard"}<ArrowRight size={16} aria-hidden /></Button>
              </>
            )}
          </div>
        </div>
      </footer>}
      </div>
    </AdminShell>
  );
}

function ProgressStep({
  complete,
  current,
  onSelect,
  disabled,
  label,
  value,
}: {
  complete: boolean;
  current?: boolean;
  onSelect?: () => void;
  disabled?: boolean;
  label: string;
  value: string;
}) {
  const content = (
    <>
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
        <span className={`block font-mono text-xs font-bold uppercase tracking-[0.05em] ${onSelect ? "underline underline-offset-4" : ""}`}>{label}</span>
        <span className="block text-xs text-[var(--admin-muted)]">{value}</span>
      </span>
    </>
  );
  const layout = "flex w-full items-center gap-3 px-4 py-3 text-left";
  return (
    <li aria-current={current ? "step" : undefined} className="aria-[current=step]:bg-[var(--admin-soft)]">
      {onSelect ? (
        <button type="button" aria-label={label} disabled={disabled} onClick={onSelect}
          className={`${layout} cursor-pointer hover:bg-[var(--admin-soft)] focus-visible:outline-2 focus-visible:-outline-offset-2`}>
          {content}
        </button>
      ) : <div className={layout}>{content}</div>}
    </li>
  );
}

function TenantSection({
  namedTenant,
  tenant,
  onRetry,
}: {
  namedTenant?: boolean;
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
            <h2 className="text-lg font-bold" id="tenant-heading">{namedTenant ? "Loading tenant" : "Preparing Demo"}</h2>
            <p className="mt-1 text-sm text-[var(--admin-muted)]">
              {namedTenant ? "Loading your tenant settings…" : "Creating the first tenant for this installation…"}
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
              {namedTenant ? "Could not load tenant setup" : "Demo tenant could not be prepared"}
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
        <h2 className="text-lg font-bold [overflow-wrap:anywhere]" id="tenant-heading">
          {namedTenant ? `${tenant.name} is ready` : "We created a demo tenant"}
        </h2>
        <p className="mt-1 text-sm text-[var(--admin-muted)]">
          {namedTenant
            ? "Connect the services this tenant will use for calls. You can change them later in Services."
            : "Tenants are used to organize workflows, integrations and calls. You can rename this tenant or create more later."}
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
