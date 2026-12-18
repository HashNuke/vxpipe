import { useMemo, useState } from "react";
import { IntegrationsApp } from "../../IntegrationsApp";
import { DirectoryRouter } from "../integrations/DirectoryRouter";
import { fixtureTenant } from "../stories/tenantDirectoryFixture";
import { StoryWorkspace } from "../stories/StoryWorkspace";
import { directoryFixture, initialCategory } from "./directoryFixture";
import type { Scenario } from "./fixtures";

export function McpServicesStory({ scenario, theme = "dark", canManagePlatform = true }: {
  scenario: Scenario; theme?: "dark" | "light"; canManagePlatform?: boolean;
}) {
  const fetchImpl = useMemo(() => directoryFixture(scenario, canManagePlatform), [scenario, canManagePlatform]);
  const [handoff, setHandoff] = useState(0);
  const path = "/t/fixture/services";
  const canEdit = scenario !== "read-only";
  return <StoryWorkspace path={path} tenant={fixtureTenant} theme={theme}>
    {navigate => <DirectoryRouter path={path + initialCategory(scenario)} onNavigate={navigate}>
      <IntegrationsApp key={handoff} scope={{ kind: "tenant", tenantKey: fixtureTenant.key, tenantName: fixtureTenant.name }}
        canEdit={canEdit && canManagePlatform} canEditApplications={canEdit} canManageMcps={canEdit} csrfToken="fixture"
        fetchImpl={fetchImpl} onNavigate={navigate} onAuthorizationRedirect={() => { fetchImpl.completeAuthorization(); setHandoff(value => value + 1); }} />
    </DirectoryRouter>}
  </StoryWorkspace>;
}
