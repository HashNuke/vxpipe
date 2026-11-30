import { CredentialTestButton } from "./CredentialTestButton";
import { Tooltip, TooltipContent, TooltipProvider, TooltipTrigger } from "./components/ui/tooltip";

export const unsupportedCredentialTestMessage = "Testing credentials is not supported for this integration.";

/** A visibly disabled Test button that stays focusable so its tooltip can explain why. */
export function UnsupportedCredentialTestButton({ connection = false }: { connection?: boolean }) {
  return <TooltipProvider>
    <Tooltip>
      <TooltipTrigger asChild>
        <CredentialTestButton testing={false} unavailable connection={connection} aria-disabled
          className="mr-auto cursor-not-allowed text-[var(--admin-muted)]" onClick={event => event.preventDefault()} />
      </TooltipTrigger>
      <TooltipContent className="setup-service-tooltip" side="top" sideOffset={8}>
        {unsupportedCredentialTestMessage}
      </TooltipContent>
    </Tooltip>
  </TooltipProvider>;
}
