import { storyModelCatalog } from "../stories/morseProviderFixture";
import { StoryNavigationContext, storyNavigation } from "../stories/storyNavigation";
import { useState } from "react";
import { FlowEditor } from "../flowEditor/flow-editor";
import { EditorTheme } from "../flowEditor/EditorTheme";
import { pageSnapshot } from "../flowEditor/page-fixtures";
import { modelCatalogFixture } from "../modelCatalogFixtures";
import { VoiceCatalogContext } from "../voiceCatalog";
import { storyVoiceCatalog } from "../voiceCatalogFixtures";
import type { Theme } from "../authentication/types";
export function NavigationEditor({ tenant, theme, backPath, onNavigate, readOnly = false }: { tenant: { key: string; name: string }; readOnly?: boolean; theme: Theme; backPath: string; onNavigate: (path: string) => void }) {
  const [revision, setRevision] = useState(3);
  const snapshot = pageSnapshot("default");
  snapshot.document = { ...snapshot.document, readOnly };
  return <StoryNavigationContext value={storyNavigation(`/t/${tenant.key}/editor`, onNavigate, tenant)}><VoiceCatalogContext.Provider value={storyVoiceCatalog}><EditorTheme theme={theme}>
    <FlowEditor snapshot={snapshot} catalog={storyModelCatalog(modelCatalogFixture)} lookups={{ phoneNumbers: async () => ({ numbers: [], nextPage: null }), telephonyServices: [], credentialNames: {}, mcpIntegrations: [] }} onReload={async () => pageSnapshot("default")} backHref={`#${backPath}`} servicesHref={`#${backPath.replace(/flows$/, "services")}`} onNavigate={path => onNavigate(path.replace(/^#/, ""))}
      execute={async request => { if (request.action === "publish") return { status: 200, revision: request.revision }; const next = revision + 1; setRevision(next); return { status: 201, revision: next, flowId: "appointments" }; }} />
  </EditorTheme></VoiceCatalogContext.Provider></StoryNavigationContext>;
}
