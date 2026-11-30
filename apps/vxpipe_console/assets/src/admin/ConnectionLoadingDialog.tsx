import { LoaderCircle } from "lucide-react";
import { Button } from "./Button";
import { ConnectionHeader } from "./ConnectionDetails";
import { ServiceLogo } from "./ServiceLogo";
import { SetupDialog } from "./SetupDialog";
import { capabilityLabels, setupProvider, type SetupProviderId, type SetupServiceScope } from "./setupCatalog";
import "./connection.css";

/** The connection dialog's frame while its settings load, so the dialog keeps its size when they arrive. */
export function ConnectionLoadingDialog({ provider: id, scope, onClose }: {
  provider: SetupProviderId;
  scope: SetupServiceScope;
  onClose: () => void;
}) {
  const provider = setupProvider(id);
  const name = provider?.name ?? "Integration settings";
  return <SetupDialog anchorTop title={name} onClose={onClose}
    headerContent={<ConnectionHeader name={name} scope={scope}
      logo={<ServiceLogo provider={id} name={name} />}
      tags={provider?.capabilities.map(capability => capabilityLabels[capability]) ?? []} />}>
    <div className="connection-form">
      <div className="connection-body connection-loading">
        <p role="status"><LoaderCircle size={16} aria-hidden="true" className="animate-spin motion-reduce:animate-none" />Loading integration settings…</p>
      </div>
      <footer className="connection-footer"><Button variant="ghost" onClick={onClose}>Cancel</Button></footer>
    </div>
  </SetupDialog>;
}
