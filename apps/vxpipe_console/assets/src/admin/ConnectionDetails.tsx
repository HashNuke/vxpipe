import { ShieldCheck } from "lucide-react";
import type { SetupConnection, SetupServiceScope } from "./setupCatalog";
import type { CredentialField } from "./serviceTypes";

export const credentialLabels = {
  apiKey: "API key",
  publicKey: "Public key",
  authToken: "Auth token",
  accountSid: "Account SID",
} satisfies Record<CredentialField, string>;

export function CredentialSummary({ fields, saved, hints }: {
  fields: CredentialField[];
  saved: CredentialField[];
  hints?: SetupConnection["secretHints"];
}) {
  return <dl className="connection-summary">
    {fields.map(field => {
      const label = credentialLabels[field];
      const hint = hints?.[field];
      return <div key={field}>
        <dt>{label}</dt>
        <dd>{saved.includes(field)
          ? <span className="connection-masked-key">{hint ? `•••• ${hint}` : "••••••••••••"}</span>
          : <span className="connection-muted">Not configured</span>}</dd>
      </div>;
    })}
  </dl>;
}

export function ConnectionOwnership({ scope }: { scope?: SetupServiceScope }) {
  return scope?.kind === "tenant" ? <p className="connection-hint connection-ownership">
    <ShieldCheck size={16} aria-hidden="true" /> Credentials belong to {scope.tenantName}.
  </p> : null;
}

export function ConnectionMessage({ message }: { message?: { text: string; kind: "error" | "success" } | null }) {
  return message ? <p className={`connection-message connection-${message.kind}`}
    role={message.kind === "error" ? "alert" : "status"}>{message.text}</p> : null;
}
