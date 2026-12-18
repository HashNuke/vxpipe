import type { ReactNode } from "react";
import { Button } from "../Button";

export function NavigationStatus({ logoutError, unavailable, onRetry, children }: {
  logoutError: boolean;
  unavailable: boolean;
  onRetry: () => void;
  children?: ReactNode;
}) {
  return <>
    {logoutError ? <p role="alert">Logout failed. Try again.</p> : null}
    {children ?? (unavailable ? <main role="alert">
      <h1>Navigation unavailable</h1>
      <p>Your workspace could not be loaded.</p>
      <Button onClick={onRetry}>Try again</Button>
    </main> : <p role="status">Loading workspace…</p>)}
  </>;
}

export function TenantFormLoading({ resource }: { resource: "permissions" | "tenant" }) {
  return <main><p role="status">{resource === "permissions" ? "Loading permissions…" : "Loading tenant…"}</p></main>;
}
