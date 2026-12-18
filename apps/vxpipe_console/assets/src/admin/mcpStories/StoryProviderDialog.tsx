import type { SipSettings } from "../TelnyxSettings";
import { TelnyxConnectionDialog } from "./TelnyxConnectionDialog";
import { ServiceSetupModal, type ServiceModalState } from "../ServiceSetupModal";
import type { SetupConnection, SetupProvider, SetupProviderId, SetupServiceScope } from "../setupCatalog";
import type { CredentialDraft, CredentialTest } from "../serviceTypes";

export type StoryProviderDialogProps = {
  sip?: SipSettings;
  state: ServiceModalState;
  onClose: () => void;
  onSubmit: (draft: CredentialDraft) => void;
  onTest?: CredentialTest;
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
    : <ServiceSetupModal {...props} onSelect={() => undefined} />;
}
