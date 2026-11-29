import { LoaderCircle } from "lucide-react";
import { useEffect, useRef } from "react";
import { TelnyxConnectionDialog } from "./TelnyxConnectionDialog";
import { ServiceCredentialForm } from "../ServiceCredentialForm";
import { SetupDialog } from "../SetupDialog";
import { Button } from "../Button";
import { TelnyxWebhookField } from "../TelnyxWebhookField";
import { telnyxWebhookUrl } from "../setupPublicOrigin";
import {
  setupProvider,
  setupProviders,
  type SetupConnection,
  type SetupProvider,
  type SetupProviderId,
  type SetupServiceScope,
} from "../setupCatalog";
import type {
  CredentialDraft,
  CredentialTestResult,
} from "../serviceTypes";

import type { ServiceModalState } from "../ServiceSetupModal";

export type StoryProviderDialogProps = {
  state: ServiceModalState;
  onClose: () => void;
  onSubmit: (draft: CredentialDraft) => void;
  onTest?: (draft: CredentialDraft) => Promise<CredentialTestResult>;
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
  applicationId?: string;
  platformApplicationId?: string;
  onSaveApplication?: (applicationId: string) => void;
};

export function StoryProviderDialog(props: StoryProviderDialogProps) {
  return props.state.provider === "telnyx" && props.telephonySetup !== false
    ? <TelnyxConnectionDialog {...props} />
    : <GenericProviderDialog {...props} />;
}

function GenericProviderDialog({
  state,
  onClose,
  onSubmit,
  onTest,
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
}: StoryProviderDialogProps) {
  const contentRef = useRef<HTMLDivElement>(null);
  const provider = state.provider
    ? setupProvider(state.provider, providers)
    : undefined;
  const selected = connections.find((item) => item.provider === provider?.id);
  const inherited =
    scope.kind === "tenant" &&
    selected?.source === "platform" &&
    !state.overriding;
  const connected = Boolean(selected) && !state.overriding;
  const lockBindingName = connected || ((provider?.id === "inworld" || provider?.id === "sarvam" || provider?.id === "mistral") && Boolean(selected));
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
    contentRef.current
      ?.querySelector<HTMLInputElement>("input:not([disabled])")
      ?.focus();
  }, [state.provider, state.overriding]);
  return (
    <SetupDialog
      anchorTop
      busy={state.status === "submitting" || state.status === "testing"}
      onClose={onClose}
      title={
        provider
          ? `${state.overriding ? "Override" : connected ? "Manage" : "Connect"} ${provider.name}`
          : "Connect a service"
      }

    >
      <div ref={contentRef} className="mcp-dialog-scroll story-provider-credentials">
        {provider ? (
          <>
            {state.status === "submitting" || state.status === "testing" ? (
              <p className="setup-validation" role="status">
                <LoaderCircle
                  aria-hidden="true"
                  className="animate-spin motion-reduce:animate-none"
                  size={16}
                />
                {state.status === "testing"
                  ? `Testing credentials with ${provider.name}…`
                  : state.operation === "removal"
                  ? "Removing service…"
                  : "Saving credentials…"}
              </p>
            ) : null}
            {inherited ? (
              <div className="setup-inherited-detail">
                {state.message ? (
                  <p className="text-sm text-[var(--admin-red)]" role="alert">
                    {state.message}
                  </p>
                ) : null}
                <p>This tenant uses the platform service. Platform credentials are managed in Platform services.</p>
                <div className="setup-scope-actions">
                  {inherited && onOverride ? (
                    <Button
                      disabled={state.status === "submitting"}
                      onClick={onOverride}
                    >
                      Override for this tenant
                    </Button>
                  ) : null}
                  {inherited && onManagePlatform ? (
                    <Button
                      disabled={state.status === "submitting"}
                      onClick={onManagePlatform}
                    >
                      Manage platform services
                    </Button>
                  ) : null}
                </div>
                {webhook}
              </div>
            ) : (
              <ServiceCredentialForm
                key={provider.id}
                initialProvider={provider.id}
                bindingName={bindingName ?? (lockBindingName ? provider.id : undefined)}
                savedFields={
                  !connected
                    ? []
                    : (selected?.savedFields ??
                      (provider.id === "twilio"
                        ? ["accountSid", "authToken"]
                        : selected?.telephonyPublicKeyConfigured
                          ? ["apiKey", "publicKey"]
                          : ["apiKey"]))
                }
                message={state.message}
                onCancel={onClose}
                onSubmit={onSubmit}
                onTest={onTest}
                showTelnyxPublicKey={telephonySetup}
                providerLocked
                showProvider={false}
                status={state.status === "testing" ? "idle" : state.status}
                submitLabel="Save"
                submittingLabel={
                  state.operation === "removal" ? "Updating…" : "Saving…"
                }
                beforeActions={<>
                  {webhook}
                </>}
              />
            )}
            {!inherited &&
            connected &&
            scope.kind === "tenant" &&
            hasPlatform &&
            onUsePlatform &&
            !state.overriding ? (
              <div className="setup-scope-actions setup-restore-platform">
                <p>
                  Switching to the platform service removes this tenant override
                  {provider.id === "telnyx"
                    ? " and changes its webhook URL"
                    : ""}
                  .
                  {provider.id === "telnyx" && webhookUrl
                    ? " Your application ID stays the same. Update its webhook URL in Telnyx after switching."
                    : ""}
                </p>
                <Button
                  disabled={state.status === "submitting"}
                  onClick={() => onUsePlatform(provider.id)}
                >
                  Use platform service
                </Button>
              </div>
            ) : null}

          </>
        ) : (
          <p className="setup-service-placeholder">
            Select a service above to enter its connection details.
          </p>
        )}
      </div>
    </SetupDialog>
  );
}
