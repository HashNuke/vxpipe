import { Button } from "./Button";
import { SetupDialog } from "./SetupDialog";
import "./connection.css";

export function RemoveCredentialsDialog({ providerName, bindingName, removing = false, onClose, onRemove }: {
  providerName: string;
  bindingName: string;
  removing?: boolean;
  onClose: () => void;
  onRemove: () => void;
}) {
  return <SetupDialog title={`Remove ${providerName} credentials?`} busy={removing}
    initialFocusSelector="[data-remove-cancel]" onClose={onClose}>
    <div className="connection-removal">
      <p>Call specs that use {bindingName} stop working until you connect it again.</p>
      <footer className="connection-footer">
        <Button data-remove-cancel variant="ghost" disabled={removing} onClick={onClose}>Cancel</Button>
        <Button variant="danger" disabled={removing} onClick={onRemove}>{removing ? "Removing…" : "Remove"}</Button>
      </footer>
    </div>
  </SetupDialog>;
}
