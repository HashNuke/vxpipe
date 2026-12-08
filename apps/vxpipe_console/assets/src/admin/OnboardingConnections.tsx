import { Check, Plus } from "lucide-react";
import { ServiceLogo } from "./ServiceLogo";
import { Tooltip, TooltipContent, TooltipProvider, TooltipTrigger } from "./components/ui/tooltip";
import { capabilityLabels, type SetupConnection, type SetupProvider, type SetupProviderId } from "./setupCatalog";

export function OnboardingConnections({ providers, connections, onManage }: {
  providers: Pick<SetupProvider, "id" | "name" | "capabilities">[];
  connections: (SetupConnection & { name: string })[];
  onManage?: (provider: SetupProviderId, bindingName?: string) => void;
}) {
  const available = providers.filter(provider =>
    !connections.some(binding => binding.provider === provider.id && binding.name === provider.id));
  return <>
    {onManage && available.length > 0 && <div className="onboarding-chips" aria-label="Add services">
      <TooltipProvider delayDuration={180}>
        {available.map(provider => (
          <Tooltip key={provider.id}>
            <TooltipTrigger asChild>
              <button type="button" className="onboarding-chip"
                aria-label={`Add ${provider.name}`} onClick={() => onManage(provider.id)}>
                <ServiceLogo name={provider.name} provider={provider.id} />
                {provider.name}<Plus size={14} aria-hidden />
              </button>
            </TooltipTrigger>
            <TooltipContent side="top" sideOffset={6} className="setup-service-tooltip">
              {provider.capabilities.map(capability => capabilityLabels[capability]).join(" · ")}
            </TooltipContent>
          </Tooltip>
        ))}
      </TooltipProvider>
    </div>}
    <section aria-label="Connected services" className="onboarding-connections">
      <h3>Connected services</h3>
      {connections.length === 0 ? <p>No services connected yet.</p> : <ul>
        {connections.map(binding => {
          const provider = providers.find(item => item.id === binding.provider);
          const name = provider?.name ?? binding.provider;
          const label = binding.name === binding.provider ? name : `${name} · ${binding.name}`;
          const capabilities = provider?.capabilities.map(capability => capabilityLabels[capability]) ?? [];
          return <li key={`${binding.provider}:${binding.name}`}>
            <button type="button" aria-description={capabilities.join(", ")} disabled={!onManage} aria-label={`Review ${label}`}
              onClick={() => onManage?.(binding.provider, binding.name)}>
              <ServiceLogo name={name} provider={binding.provider} /><strong>{label}</strong>
              <span className="onboarding-capabilities">{capabilities.map(capability =>
                <span key={capability}>{capability}</span>)}</span>
              <span className="onboarding-connection-status">{binding.status === "connected" ? <><Check size={14} aria-hidden />Connected</> : binding.status === "invalid" ? "Needs attention" : "Unavailable"}</span>
            </button>
          </li>;
        })}
      </ul>}
    </section>
  </>;
}
