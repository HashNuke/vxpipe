import type { ReactNode } from "react";

const failures = {
  creation: ["Access unavailable", "Your role does not allow tenant creation."],
  editing: ["Access unavailable", "Your role does not allow tenant editing."],
  denied: ["Access unavailable", "Your role does not allow tenant editing."],
  missing: ["Tenant not found", "This tenant could not be found."],
  unavailable: ["Tenant unavailable", "This tenant could not be loaded."],
};

export function TenantFormError({ reason, back }: { reason: keyof typeof failures; back: ReactNode }) {
  const [title, message] = failures[reason];
  const alert = reason !== "creation" && reason !== "editing";
  return <main><h1>{title}</h1><p role={alert ? "alert" : undefined}>{message}</p>{back}</main>;
}
