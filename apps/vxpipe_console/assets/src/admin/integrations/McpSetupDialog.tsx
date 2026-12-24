import { useState, type ComponentProps } from "react";
import { Button } from "../Button";
import { CustomMcpDialog } from "./CustomMcpDialog";
import { SelectField } from "./FormControls";
import { McpDialogView } from "./McpDialogView";
import type { EndpointSetup } from "./listedMcp";

export function McpSetupDialog({ setup, ...props }: ComponentProps<typeof CustomMcpDialog> & { setup?: EndpointSetup }) {
  const [choice, setChoice] = useState("");
  if (!setup || !props.tenantKey) return <CustomMcpDialog {...props} />;
  const title = `Connect ${setup.name}`;
  if (setup.type === "custom") {
    const { setup_notes, setup_url, documentation_url } = setup.guidance;
    return <CustomMcpDialog {...props} setupTitle={title} endpointControl={<div className="mb-4 grid gap-2">
      <p className="mcp-hint whitespace-pre-wrap break-words">{setup_notes}</p>
      <div className="flex flex-wrap gap-4 text-sm">
        {setup_url && <a className="underline" href={setup_url} target="_blank" rel="noopener noreferrer">Setup</a>}
        {documentation_url && <a className="underline" href={documentation_url} target="_blank" rel="noopener noreferrer">Documentation</a>}
      </div>
      <p className="mcp-hint">Check the server address before entering credentials. This will be saved as a custom connection.</p>
    </div>} />;
  }
  const selector = <SelectField label={setup.label} hint={choice ? "Changing this selection clears entered credentials." : undefined} value={choice} onChange={setChoice}>
    <option value="" disabled>Choose an option</option>
    {setup.options.map(({ label, listing }) => <option key={listing.choice} value={listing.choice}>{label}</option>)}
  </SelectField>;
  const selected = setup.options.find(option => option.listing.choice === choice);
  // A new destination starts a clean form, including credentials and in-flight discovery.
  if (selected) return <CustomMcpDialog {...props} key={choice} listing={selected.listing} endpointControl={selector} />;
  return <McpDialogView title={title} busy={false} inherited={false} onClose={props.onClose}
    scope={{kind: "tenant", tenantKey: props.tenantKey, tenantName: props.tenantName ?? ""}}
    form={<div className="mcp-dialog-form">
      <div className="mcp-dialog-scroll"><section className="mcp-form-section">{selector}</section></div>
      <footer className="mcp-dialog-footer"><Button onClick={props.onClose}>Cancel</Button><Button disabled className="mcp-primary">Connect</Button></footer>
    </div>} />;
}
