import { Check, Plus } from "lucide-react";
import { ServiceLogo } from "./ServiceLogo";
import type { SetupConnection, SetupProviderId } from "./setupCatalog";

export function OnboardingConnections({ providers, connections, onManage }: {
  providers: { id: SetupProviderId; name: string }[];
  connections: (SetupConnection & { name: string })[];
  onManage?: (provider: SetupProviderId, bindingName?: string) => void;
}) {
  const available = providers.filter(provider =>
    !connections.some(binding => binding.provider === provider.id && binding.name === provider.id));
  return <>
    {onManage && available.length > 0 && <div className="onboarding-chips" aria-label="Add services">
      {available.map(provider => <button key={provider.id} type="button" className="onboarding-chip"
        aria-label={`Add ${provider.name}`} onClick={() => onManage(provider.id)}>
        <ServiceLogo name={provider.name} provider={provider.id} />
        {provider.name}<Plus size={14} aria-hidden />
      </button>)}
    </div>}
    <section aria-label="Connected services" className="onboarding-connections">
      <h3>Connected services</h3>
      {connections.length === 0 ? <p>No services connected yet.</p> : <ul>
        {connections.map(binding => {
          const provider = providers.find(item => item.id === binding.provider);
          const name = provider?.name ?? binding.provider;
          const label = binding.name === binding.provider ? name : `${name} · ${binding.name}`;
          return <li key={`${binding.provider}:${binding.name}`}>
            <button type="button" disabled={!onManage} aria-label={`Review ${label}`}
              onClick={() => onManage?.(binding.provider, binding.name)}>
              <ServiceLogo name={name} provider={binding.provider} /><strong>{label}</strong>
              <span>{binding.status === "connected" ? <><Check size={14} aria-hidden />Connected</> : binding.status === "invalid" ? "Needs attention" : "Unavailable"}</span>
            </button>
          </li>;
        })}
      </ul>}
    </section>
  </>;
}
