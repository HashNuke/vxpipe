import { ConnectionMessage } from "./ConnectionDetails";
import { ServiceLogo } from "./ServiceLogo";
import "./connection.css";
import { useEffect, useRef, useState } from "react";
import { ServiceCredentialForm } from "./ServiceCredentialForm";
import { SetupDialog } from "./SetupDialog";
import { Button } from "./Button";
import { TelnyxWebhookField } from "./TelnyxWebhookField";
import { telnyxWebhookUrl } from "./setupPublicOrigin";
import {
  capabilityLabels,
  setupProvider,
  setupProviders,
  type SetupConnection,
  type SetupProvider,
  type SetupProviderId,
  type SetupServiceScope,
} from "./setupCatalog";
import type {
  CredentialDraft,
  CredentialTest,
} from "./serviceTypes";

export type ServiceModalState = {
  provider: SetupProviderId | null;
  status: "idle" | "testing" | "submitting" | "error";
  message?: string;
  overriding?: boolean;
  operation?: "credentials" | "removal";
};

export function ServiceSetupModal({
  state,
  onClose,
  onSubmit,
  onTest,
  onSelect,
  connections = [],
  providers = setupProviders,
  scope,
  publicOrigin,
  webhookUrls,
  platformConnections = [],
  onOverride,
  onUsePlatform,
  onManagePlatform,
  telephonySetup = true,
  bindingName,
}: {
  state: ServiceModalState;
  onClose: () => void;
  onSubmit: (draft: CredentialDraft) => void;
  onTest?: CredentialTest;
  onSelect: (provider: SetupProviderId | null) => void;
  connections?: SetupConnection[];
  providers?: SetupProvider[];
  scope: SetupServiceScope;
  publicOrigin?: string;
  webhookUrls?: { platform: string; tenant: string | null };
  telephonySetup?: boolean;
  bindingName?: string;
  onManagePlatform?: () => void;
  platformConnections?: SetupConnection[];
  onOverride?: () => void;
  onUsePlatform?: (provider: SetupProviderId) => void;
}) {
  const [testing, setTesting] = useState(false);
  const inheritedRef = useRef<HTMLDivElement>(null);
  const provider = state.provider
    ? setupProvider(state.provider, providers)
    : undefined;
  const selected = connections.find((item) => item.provider === provider?.id);
  const inherited =
    scope.kind === "tenant" &&
    selected?.source === "platform" &&
    !state.overriding;
  const connection = state.overriding ? undefined : selected;
  const connected = Boolean(connection);
  const lockBindingName = connected || (provider?.id === "fish_audio" && Boolean(selected));
  const hasPlatform = platformConnections.some(
    (item) => item.provider === provider?.id,
  );
  const effectiveScope = inherited ? { kind: "platform" as const } : scope;
  const webhookUrl = webhookUrls
    ? effectiveScope.kind === "platform"
      ? webhookUrls.platform
      : webhookUrls.tenant
    : publicOrigin
      ? telnyxWebhookUrl(publicOrigin, effectiveScope)
      : null;
  const webhook =
    provider?.id === "telnyx" &&
    webhookUrl &&
    telephonySetup &&
    (!bindingName || bindingName === "telnyx") ? (
      <>
        <TelnyxWebhookField key={webhookUrl} url={webhookUrl} />
        {state.overriding ? (
          <p className="setup-secret-note">
            Update your Telnyx Voice API application to use this tenant webhook
            URL after saving.
          </p>
        ) : null}
      </>
    ) : null;
  useEffect(() => {
    if (inherited) inheritedRef.current?.closest("[role=dialog]")
      ?.querySelector<HTMLButtonElement>("[aria-label='Close dialog']")?.focus();
  }, [inherited]);

  const pending = state.status === "submitting" || state.status === "testing" || testing;
  const testCredentials: CredentialTest | undefined = onTest ? async (draft, context) => {
    setTesting(true);
    try {
      return context ? await onTest(draft, context) : await onTest(draft);
    } finally {
      setTesting(false);
    }
  } : undefined;
  const savedFields = connection?.savedFields ?? (provider?.id === "twilio"
    ? ["accountSid", "authToken"] as const
    : connection?.telephonyPublicKeyConfigured ? ["apiKey", "publicKey"] as const
      : ["apiKey"] as const);
  const override = onOverride ? <Button type="button" variant="ghost" disabled={pending}
    onClick={onOverride}>Override</Button> : null;

  return (
    <SetupDialog
      anchorTop
      busy={pending}
      onClose={onClose}
      title={provider?.name ?? "Connect a service"}
      initialFocusSelector={connected ? inherited ? "[aria-label='Close dialog']" : "[data-connection-edit]" : undefined}
      headerContent={provider ? <div className="connection-title">
        <ServiceLogo provider={provider.id} name={provider.name} />
        <div>
          <span>{provider.name}</span>
          <p>{scope.kind === "tenant" ? scope.tenantName : "Platform connection"}</p>
          <div className="setup-tags">
            {provider.capabilities.map(capability => <span key={capability}>{capabilityLabels[capability]}</span>)}
          </div>
        </div>
      </div> : <div className="setup-service-header">
        <div className="setup-service-heading">
          <select aria-label="Service" disabled={pending} value={state.provider ?? ""}
            onChange={event => onSelect(event.target.value ? event.target.value as SetupProviderId : null)}>
            <option value="">Select a service</option>
            {providers.map(item => <option key={item.id} value={item.id}>{item.name}</option>)}
          </select>
        </div>
      </div>}
    >
      {provider ? inherited ? (
        <div className="connection-form" ref={inheritedRef}>
          <div className="connection-body">
            <section>
              <div className="connection-heading">
                <h3>Credentials</h3>
                <div className="connection-actions">{override}</div>
              </div>
              <p>This tenant uses the platform service. Platform credentials are managed in Platform services.</p>
            </section>
            {webhook}
          </div>
          <ConnectionMessage message={state.message ? { kind: "error", text: state.message } : null} />
          <footer className="connection-footer">
            {onManagePlatform && <Button disabled={pending} onClick={onManagePlatform}>Manage platform services</Button>}
            <Button variant="ghost" disabled={pending} onClick={onClose}>Cancel</Button>
          </footer>
        </div>
      ) : (
        <ServiceCredentialForm
          key={`${provider.id}:${state.overriding ? "override" : "direct"}`}
          initialProvider={provider.id}
          bindingName={bindingName ?? (lockBindingName ? provider.id : undefined)}
          scope={scope}
          connection={connection}
          savedFields={connection ? [...savedFields] : []}
          message={state.message}
          onCancel={onClose}
          onSubmit={onSubmit}
          onTest={testCredentials}
          showTelnyxPublicKey={telephonySetup}
          providerLocked
          showProvider={false}
          status={state.status === "testing" ? "idle" : state.status}
          submittingLabel={state.operation === "removal" ? "Updating…" : "Saving…"}
          beforeActions={webhook}
          sectionActions={connected && scope.kind === "tenant" && hasPlatform && onUsePlatform
            ? <Button type="button" variant="ghost" disabled={pending}
                onClick={() => onUsePlatform(provider.id)}>Use platform default</Button>
            : null}
        />
      ) : <p className="setup-service-placeholder">Select a service above to enter its connection details.</p>}
    </SetupDialog>
  );
}
