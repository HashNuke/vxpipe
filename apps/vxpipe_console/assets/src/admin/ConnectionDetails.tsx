import type { ReactNode } from "react";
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
          ? <span className="connection-masked-key">{hint ? `••••${hint}` : "••••••••••••"}</span>
          : <span className="connection-muted">Not configured</span>}</dd>
      </div>;
    })}
  </dl>;
}

/** Logo, provider name, owner and capability tags, shared by every connection dialog and its loading state. */
export function ConnectionHeader({ name, logo, scope, tags = [] }: {
  name: string;
  logo: ReactNode;
  scope: SetupServiceScope;
  tags?: string[];
}) {
  return <div className="connection-title">
    {logo}
    <div>
      <span>{name}</span>
      <p>{scope.kind === "platform" ? "Platform connection"
        : scope.tenantName ? <><em>{scope.tenantName}</em> tenant</> : "Tenant connection"}</p>
      {tags.length ? <div className="setup-tags">{tags.map(tag => <span key={tag}>{tag}</span>)}</div> : null}
    </div>
  </div>;
}

export function ConnectionMessage({ message }: { message?: { text: string; kind: "error" | "success" } | null }) {
  return message ? <p className={`connection-message connection-${message.kind}`}
    role={message.kind === "error" ? "alert" : "status"}>{message.text}</p> : null;
}
