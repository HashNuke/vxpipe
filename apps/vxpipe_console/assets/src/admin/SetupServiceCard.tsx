import * as Popover from "@radix-ui/react-popover";
import { CircleAlert, CheckCheck, EllipsisVertical, Pencil, Trash2, TriangleAlert } from "lucide-react";
import { Tooltip, TooltipContent, TooltipProvider, TooltipTrigger } from "./components/ui/tooltip";
import { Button } from "./Button";
import { ServiceLogo } from "./ServiceLogo";
import {
  capabilityLabels,
  type SetupConnection,
  type SetupProvider,
} from "./setupCatalog";

export function SetupServiceCard({
  provider,
  connection,
  onSelect,
  onRemoveCredentials,
  platform = false,
  overridesPlatform = false,
  busy = false,
  removing = false,
  readOnly = false,
  layout = "card",
}: {
  provider: SetupProvider;
  connection?: SetupConnection;
  onSelect: () => void;
  onRemoveCredentials?: () => void;
  platform?: boolean;
  overridesPlatform?: boolean;
  busy?: boolean;
  removing?: boolean;
  readOnly?: boolean;
  layout?: "card" | "row";
}) {
  const issue = connection?.status === "invalid"
    ? "Credentials need attention"
    : connection?.status === "unavailable"
      ? "Credential validation is unavailable. Try again."
      : null;
  const connected = connection?.status === "connected";
  const needsPublicKey =
    provider.id === "telnyx" && !connection?.telephonyPublicKeyConfigured;
  const source = !platform && overridesPlatform ? "Tenant override" : null;
  const actions = (
        <div className="setup-service-card-actions">
          {issue ? (
            <TooltipProvider>
              <Tooltip>
                <TooltipTrigger asChild>
                  <span tabIndex={0} aria-label={issue} className="setup-service-status setup-service-status-error">
                    <CircleAlert aria-hidden="true" size={18} />
                  </span>
                </TooltipTrigger>
                <TooltipContent className="setup-service-tooltip" side="top" sideOffset={8}>
                  {issue}
                </TooltipContent>
              </Tooltip>
            </TooltipProvider>
          ) : connected ? (
            <span className="setup-service-status" title="Connected">
              <CheckCheck aria-hidden="true" size={18} />
              <span className="sr-only">Connected</span>
            </span>
          ) : null}
          {!readOnly ? <div
            aria-label={`${provider.name} actions`}
            className="setup-service-card-button-group"
            role="group"
          >
            <Button
              aria-label={`${connection ? "Manage" : "Connect"} ${provider.name}`}
              className="setup-service-edit"
              disabled={busy}
              onClick={onSelect}
              title={`${connection ? "Manage" : "Connect"} ${provider.name}`}
              type="button"
              variant="ghost"
            >
              {layout === "row" ? "Manage" : <Pencil aria-hidden="true" size={16} />}
            </Button>
            {onRemoveCredentials ? (
              <Popover.Root>
                <Popover.Trigger asChild>
                  <Button
                    aria-label={`More actions for ${provider.name}`}
                    className="setup-service-more"
                    disabled={busy}
                    title={`More actions for ${provider.name}`}
                    type="button"
                    variant="ghost"
                  >
                    <EllipsisVertical aria-hidden="true" size={16} />
                  </Button>
                </Popover.Trigger>
                <Popover.Content
                  align="end"
                  aria-label={`${provider.name} options`}
                  className="setup-service-card-menu shadow-sm"
                  collisionPadding={8}
                  sideOffset={6}
                >
                  <Popover.Close asChild>
                    <button
                      className="setup-service-card-menu-item"
                      onClick={onRemoveCredentials}
                      type="button"
                    >
                      <Trash2 aria-hidden="true" size={16} />
                      Remove credentials
                    </button>
                  </Popover.Close>
                </Popover.Content>
              </Popover.Root>
            ) : null}
          </div> : null}
        </div>
  );
  const languageNote = provider.id === "zenmux" && provider.capabilities.includes("tts")
    ? <p>ZenMux uses the language of the input text.</p> : null;
  const tags = (
        <div className="setup-tags">
          {provider.capabilities.map((capability) => (
            <span key={capability}>
              {capabilityLabels[capability]}
              {capability === "telephony" && connected && needsPublicKey ? (
                <span
                  className="setup-capability-warning"
                  title="Public key needed"
                >
                  <TriangleAlert aria-hidden="true" size={13} />
                  <span className="sr-only">Public key needed</span>
                </span>
              ) : null}
            </span>
          ))}
        </div>
  );
  if (layout === "row") return <article aria-label={provider.name} aria-busy={removing || undefined} className="service-directory-row connected-provider-row">
    <ServiceLogo name={provider.name} provider={provider.id} />
    <div className="service-directory-name">
      <h3>{provider.name}</h3>
      {source && <p>{source}</p>}
      {removing && <p role="status">Removing credentials…</p>}
      {tags}
      {languageNote}
    </div>
    {actions}
  </article>;
  return (
    <article
      aria-label={provider.name}
      aria-busy={removing || undefined}
      className="setup-service-card setup-saved-service"
    >
      <div className="setup-service-card-heading">
        <ServiceLogo name={provider.name} provider={provider.id} />
        <h3>{provider.name}</h3>
        {actions}
      </div>
      {source ? <p className="setup-service-source">{source}</p> : null}
      {removing ? <p role="status">Removing credentials…</p> : null}
      <div className="setup-service-card-footer">
        {tags}
        {languageNote}
      </div>
    </article>
  );
}
