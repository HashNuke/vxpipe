import type { ComponentProps } from "react";
import { ScopedServicesApp } from "./ScopedServicesApp";
import { IntegrationsDirectory } from "./admin/integrations/IntegrationsDirectory";

/** Production directory presentation with the existing native credential lifecycle. */
export function IntegrationsApp({ canManageMcps = false, canManageDestinations = false, actorId, onAuthorizationRedirect, ...props }: Omit<ComponentProps<typeof ScopedServicesApp>, "renderInventory"> & { canManageMcps?: boolean; canManageDestinations?: boolean; actorId?: string; onAuthorizationRedirect?: (url: string) => void }) {
  const tenantKey = props.scope.kind === "tenant" ? props.scope.tenantKey : null;
  return <ScopedServicesApp {...props}
    renderInventory={({ revision, onManage, onRemove, removingProvider }) => <IntegrationsDirectory tenantKey={tenantKey} actorId={actorId} onAuthorizationRedirect={onAuthorizationRedirect} csrfToken={props.csrfToken} canEdit={props.canEdit ?? true} canEditApplications={props.canEditApplications ?? props.canEdit ?? true} canManageMcps={canManageMcps} canManageDestinations={canManageDestinations}
      onRemove={onRemove} removingProvider={removingProvider} fetchImpl={props.fetchImpl} onSessionExpired={props.onSessionExpired} revision={revision}
      onManage={(provider, connection) => onManage(provider, connection?.name)} />} />;
}
