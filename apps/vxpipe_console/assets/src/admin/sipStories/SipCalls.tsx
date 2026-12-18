import { FlowCallsPage } from "../FlowCallsPage";
import { StoryWorkspace } from "../stories/StoryWorkspace";
import { adminStoryHref } from "../adminStoryHref";
import { useAdminStoryNavigation } from "../useAdminStoryNavigation";
import { SipCallDetails } from "./SipCallDetails";
import { calls, directoryCalls } from "./sampleCalls";

export function SipCalls({ directory = false, details = false, qualityFirst = false, onWorkspaceNavigate }: {
  directory?: boolean;
  details?: boolean;
  qualityFirst?: boolean;
  onWorkspaceNavigate?: (path: string) => boolean;
}) {
  const tenant = { key: directory ? "tenant-a" : "library", name: "City Library", timezone: "UTC" };
  const path = `/t/${tenant.key}/calls`;
  const { route, navigate } = useAdminStoryNavigation(path);
  const rows = directory ? directoryCalls : calls;
  const story = directory ? "sip-examples--call-directory" : "asterisk-sip--calls";
  const href = (path: string) => `./iframe.html?id=vxpipe-console-${story}&viewMode=story#${path}`;
  const selected = route.page === "call-details" && route.tenantKey === tenant.key
    ? rows.find(call => call.id === route.callId)
    : details || qualityFirst ? rows[0] : undefined;
  if (selected) {
    return <SipCallDetails key={selected.id} call={selected} tenant={tenant} qualityFirst={qualityFirst}
      contextHref={path => path.includes("/calls?") ? href(path) : adminStoryHref(path, "dark")} />;
  }
  const selectedFlowId = route.page === "calls" && route.tenantKey === tenant.key ? route.flowId ?? null : null;
  const flows = Array.from(new Map(rows.map(call => [call.flowId, call.flow])), ([id, name]) => ({ id, name }));
  return (
    <StoryWorkspace tenant={tenant} path={path} breadcrumbs={false} onWorkspaceNavigate={onWorkspaceNavigate}>
      <FlowCallsPage
        callHref={id => href(`/admin/tenants/${tenant.key}/calls/${id}`)}
        onSelectFlow={flowId => navigate({ page: "calls", tenantKey: tenant.key, flowId: flowId ?? undefined })}
        state={{
          status: "ready", tenant, flows, selectedFlowId,
          calls: rows.filter(call => !selectedFlowId || call.flowId === selectedFlowId).map(call => {
            return {
              id: call.id, flowId: call.flowId, flowName: call.flow, flowRevision: 3,
              state: "ended", direction: call.incoming ? "incoming" : "outgoing",
              phoneNumber: call.remote === "Withheld" ? null : call.remote,
              localAccountName: call.account, localExtension: call.extension,
              durationMs: call.seconds * 1000, createdAt: call.createdAt,
            };
          }),
          pagination: directory ? { label: "1–2 of 2", hasNext: false, hasPrevious: false } : null,
        }}
      />
    </StoryWorkspace>
  );
}
