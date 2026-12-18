import { TenantSetupFixture } from "./TenantSetupFixture";
import { NavigationServices } from "../navigation/NavigationServices";
import { fixtureTenant } from "../integrations/tenantDirectoryFixture";
import { ApiKeysStory } from "../apiKeys/ApiKeysStory";
import type { ComponentProps } from "react";

import { StoryWorkspace } from "./StoryWorkspace";
export type OnboardingScenario =
  | "platform-services"
  | "platform-configured"
  | "platform-telnyx"
  | "inherited-services"
  | "tenant-override"
  | "tenant-override-error"
  | "service-picker"
  | "creating-tenant"
  | "choose-services"
  | "enter-credentials"
  | "validating"
  | "validation-error"
  | "provider-unavailable"
  | "speech-connected"
  | "voice-ready"
  | "multiple-providers"
  | "rime"
  | "unavailable"
  | "renamed-tenant"
  | "telnyx-credentials"
  | "telnyx-ai-only"
  | "telnyx-connected"
  | "telnyx-inherited"
  | "telnyx-inherited-empty"
  | "telnyx-application-override"
  | "telnyx-credentials-override"
  | "telnyx-override"
  | "new-tenant-setup"
  | "api-keys"
  | "api-key-full-access"
  | "api-key-creating"
  | "api-key-error"
  | "api-key-created"
  | "api-key-existing";

export function SetupStory(props: ComponentProps<typeof TenantSetupFixture>) {
  if (props.scenario.startsWith("platform-")) return <StoryWorkspace path="/platform/services" theme={props.theme}>
    {navigate => <NavigationServices platform tenant={fixtureTenant} onNavigate={navigate}
      configured={props.scenario === "platform-configured"} category={props.scenario === "platform-telnyx" ? "telephony" : undefined} />}
  </StoryWorkspace>;
  if (props.scenario.startsWith("api-key")) return <ApiKeysStory theme={props.theme}
    initialCreating={!["api-key-existing", "api-key-created"].includes(props.scenario)}
    initialKind={props.scenario === "api-key-full-access" ? "full" : "calls"}
    scenario={props.scenario === "api-key-error" ? "error" : props.scenario === "api-key-creating" ? "creating" : "existing"} />;
  return <TenantSetupFixture {...props} />;
}
