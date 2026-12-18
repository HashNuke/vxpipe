import { TenantSetupFixture } from "./TenantSetupFixture";
import { NavigationServices } from "../navigation/NavigationServices";
import { fixtureTenant } from "../integrations/tenantDirectoryFixture";
import { ApiKeysStory } from "../apiKeys/ApiKeysStory";
import type { ComponentProps } from "react";
import { OnboardingStory } from "../OnboardingStory";
import { StoryWorkspace } from "./StoryWorkspace";
export function SetupStory(props: Omit<ComponentProps<typeof OnboardingStory>, "renderFrame">) {
  if (props.scenario.startsWith("platform-")) return <StoryWorkspace path="/platform/services" theme={props.theme}>
    {navigate => <NavigationServices platform tenant={fixtureTenant} onNavigate={navigate}
      configured={props.scenario === "platform-configured"} category={props.scenario === "platform-telnyx" ? "telephony" : undefined} />}
  </StoryWorkspace>;
  if (props.scenario.startsWith("api-key")) return <ApiKeysStory theme={props.theme}
    initialCreating={!["api-key-existing", "api-key-created"].includes(props.scenario)}
    initialKind={props.scenario === "api-key-full-access" ? "full" : "calls"}
    scenario={props.scenario === "api-key-error" ? "error" : props.scenario === "api-key-creating" ? "creating" : "existing"} />;
  if (!["blocked-samples", "samples", "loading-samples", "sample-error", "complete"].includes(props.scenario)) {
    return <TenantSetupFixture {...props} />;
  }
  return <OnboardingStory {...props} renderFrame={(content, page, tenant, navigate) => <StoryWorkspace theme={props.theme}
    path={page === "platform" ? "/platform/services" : page === "tenants" ? "/tenants" : `/t/${tenant.key}/${page === "samples" ? "samples" : "services"}`}
    onWorkspaceNavigate={path => {
      if (path === `/t/${tenant.key}/services`) { navigate("services"); return true; }
      return false;
    }}
    tenant={page === "platform" || page === "tenants" ? undefined : tenant}>{content}</StoryWorkspace>} />;
}
