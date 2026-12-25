import { TenantFormLoading } from "./NavigationStatus";
import { TenantFormError } from "./TenantFormError";
import { useState } from "react";
import { Link, useNavigate } from "react-router";
import { Button } from "../Button";
import { canCreateTenants, hasTenantServiceRead, membershipAccess } from "../authentication/access";
import { useConsoleNavigation } from "./navigationContext";

import { validateTenantName } from "./tenantEditValidation";

export function TenantCreationForm({ onCreate, onCancel }: { onCreate: (name: string) => Promise<void>; onCancel: () => void }) {
  const [name, setName] = useState("");
  const [touched, setTouched] = useState(false);
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState(false);
  const nameError = validateTenantName(name);
  const showNameError = touched && nameError !== undefined;
  const valid = nameError === undefined;
  return <main><div className="navigation-heading"><div><h1>New tenant</h1></div></div>
    <form className="setup-create-form max-w-lg" onSubmit={async event => {
      event.preventDefault();
      setTouched(true);
      if (busy || !valid) return;
      setBusy(true); setError(false);
      try { await onCreate(name.trim()); } catch { setError(true); } finally { setBusy(false); }
    }}>
      <label>Give your tenant a name<input autoComplete="off" required disabled={busy} value={name} onChange={event => { setName(event.target.value); setTouched(true); }} /></label>
      {showNameError ? <p role="alert" className="setup-error">{nameError}</p> : null}
      {error ? <p role="alert" className="setup-error">Could not create the tenant. Please try again.</p> : null}
      <div className="setup-create-actions"><Button type="button" variant="ghost" disabled={busy} onClick={onCancel}>Cancel</Button><Button type="submit" disabled={busy || !valid}>{busy ? "Creating…" : "Create tenant"}</Button></div>
    </form>
  </main>;
}
export function TenantCreationPage() {
  const { api, session, sessionUnavailable, data, fail } = useConsoleNavigation();
  const navigate = useNavigate();
  if (!session && !sessionUnavailable) return <TenantFormLoading resource="permissions" />;
  if (!session || !canCreateTenants(session.role)) return <TenantFormError reason="creation" back={<Link to={data.directoryPath}>Back to tenants</Link>} />;
  return <TenantCreationForm onCancel={() => void navigate(data.directoryPath)} onCreate={async name => {
    try {
      const key = await api.createTenant(name);
      const setup = hasTenantServiceRead(session.role, membershipAccess(session.user, key));
      await navigate(`/t/${key}/${setup ? "getting-started" : "dashboard"}`, { replace: true });
    }
    catch (error) { fail(error); throw error; }
  }} />;
}
