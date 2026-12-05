const fieldLabels = {
  bearer_token: "Bearer token", username: "Username", password: "Password",
  request_header: "Request header", request_headers: "Request headers",
  client_id: "Client ID", client_secret: "Client secret", private_key: "Private key", key_id: "Key ID",
  access_token: "Access token", refresh_token: "Refresh token",
  authorization_parameter: "Authorization parameter", token_parameter: "Token parameter",
};

export type McpCredentialField = keyof typeof fieldLabels;

export function parseCredentialFields(value: unknown): McpCredentialField[] {
  return Array.isArray(value) ? value.filter((key): key is McpCredentialField =>
    typeof key === "string" && Object.hasOwn(fieldLabels, key)) : [];
}

export function McpCredentialSummary({ fields, apiKey }: { fields: McpCredentialField[]; apiKey: boolean }) {
  const counts = new Map<McpCredentialField, number>();
  return <dl className="connection-summary">{fields.map(field => {
    const number = (counts.get(field) ?? 0) + 1;
    counts.set(field, number);
    const label = apiKey && (field === "request_header" || field === "request_headers") ? "API key" : fieldLabels[field];
    const title = fields.indexOf(field) === fields.lastIndexOf(field) ? label : `${label} ${number}`;
    return <div key={`${field}-${number}`}><dt>{title}</dt><dd>
      <span className="connection-masked-key" role="img" aria-label={`${title} saved`}>••••••••••••</span>
    </dd></div>;
  })}</dl>;
}
