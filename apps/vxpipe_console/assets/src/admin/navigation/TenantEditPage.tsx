import { useEffect, useMemo, useState } from "react";
import { Link, useNavigate, useParams } from "react-router";
import { CopyButton } from "../CopyButton";
import { Button } from "../Button";
import { canCreateTenants } from "../authentication/access";
import { useConsoleNavigation } from "./navigationContext";
import { NavigationError } from "./navigationApi";
import { availableTimezones, validateTenantName, validateTimezone } from "./tenantEditValidation";

export function TenantEditForm({ tenantKey, initialName, initialTimezone, onSave, onCancel }: {
  tenantKey: string;
  initialName: string;
  initialTimezone: string;
  onSave: (input: { name: string; timezone: string }) => Promise<void>;
  onCancel: () => void;
}) {
  const [name, setName] = useState(initialName);
  const [timezone, setTimezone] = useState(initialTimezone);
  const [nameTouched, setNameTouched] = useState(false);
  const [timezoneTouched, setTimezoneTouched] = useState(false);
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState(false);
  const timezones = useMemo(() => availableTimezones(), []);

  const nameError = validateTenantName(name);
  const timezoneError = validateTimezone(timezone);
  const showNameError = nameTouched && nameError !== undefined;
  const showTimezoneError = timezoneTouched && timezoneError !== undefined;
  const valid = nameError === undefined && timezoneError === undefined;

  return <main><div className="navigation-heading"><div><h1>Edit tenant</h1></div></div>
    <form className="setup-create-form max-w-lg" onSubmit={async (event) => {
      event.preventDefault();
      setNameTouched(true); setTimezoneTouched(true);
      if (busy || !valid) return;
      setBusy(true); setError(false);
      try { await onSave({ name: name.trim(), timezone: timezone.trim() }); } catch { setError(true); } finally { setBusy(false); }
    }}>
      <label>Tenant name<input autoComplete="off" required disabled={busy} value={name}
        aria-invalid={showNameError ? "true" : undefined} aria-describedby={showNameError ? "tenant-name-error" : undefined}
        onChange={(event) => { setName(event.target.value); setNameTouched(true); }} /></label>
      {showNameError ? <p id="tenant-name-error" role="alert" className="setup-error">{nameError}</p> : null}
      <label>Timezone<input autoComplete="off" required maxLength={64} disabled={busy} value={timezone} list="tenant-timezones"
        aria-invalid={showTimezoneError ? "true" : undefined} aria-describedby={showTimezoneError ? "tenant-timezone-error" : undefined}
        onChange={(event) => { setTimezone(event.target.value); setTimezoneTouched(true); }} /></label>
      <datalist id="tenant-timezones">{timezones.map((zone) => <option key={zone} value={zone} />)}</datalist>
      {showTimezoneError ? <p id="tenant-timezone-error" role="alert" className="setup-error">{timezoneError}</p> : null}
      {error ? <p role="alert" className="setup-error">Could not save the tenant. Please try again.</p> : null}
      <div className="setup-create-actions">
        <Button type="button" variant="ghost" disabled={busy} onClick={onCancel}>Cancel</Button>
        <Button type="submit" disabled={busy || !valid}>{busy ? "Saving…" : "Save changes"}</Button>
      </div>
    </form>
    <section aria-label="Tenant key" className="mt-8 flex max-w-lg flex-wrap items-center justify-between gap-3 border-t border-[var(--admin-line)] pt-5">
      <div className="min-w-0">
        <h2 className="text-xs font-medium text-[var(--admin-muted)]">Tenant key</h2>
        <code className="mt-1 block select-all break-all text-sm">{tenantKey}</code>
      </div>
      <CopyButton value={tenantKey} aria-label="Copy tenant key" errorMessage="Select the tenant key and copy it manually." />
    </section>
  </main>;
}

export function TenantEditPage() {
  const { tenantKey = "" } = useParams();
  const { api, session, sessionUnavailable, data, fail } = useConsoleNavigation();
  const navigate = useNavigate();
  const [detail, setDetail] = useState<{ name: string; timezone: string } | undefined>();
  const [status, setStatus] = useState<"loading" | "missing" | "denied" | "unavailable">("loading");

  const authorized = !!session && canCreateTenants(session.role);

  useEffect(() => {
    if (!tenantKey) {
      setStatus("missing");
      return;
    }
    if (!session && !sessionUnavailable) return;
    if (sessionUnavailable) {
      setStatus("unavailable");
      return;
    }
    if (!authorized) return;
    const controller = new AbortController();
    setDetail(undefined);
    setStatus("loading");
    api.tenantDetail(tenantKey, controller.signal).then((value) => {
      if (controller.signal.aborted) return;
      setDetail({ name: value.name, timezone: value.timezone });
    }).catch((error: unknown) => {
      if (controller.signal.aborted) return;
      if (error instanceof NavigationError && error.status === 401) {
        fail(error);
        setStatus("unavailable");
      } else if (error instanceof NavigationError && error.status === 404) {
        setStatus("missing");
      } else if (error instanceof NavigationError && error.status === 403) {
        setStatus("denied");
      } else {
        setStatus("unavailable");
      }
    });
    return () => controller.abort();
  }, [api, tenantKey, session, sessionUnavailable, authorized, fail]);

  if (!session && !sessionUnavailable) return <main><p role="status">Loading tenant…</p></main>;
  if (!session || !authorized) {
    return <main><h1>Access unavailable</h1><p>Your role does not allow tenant editing.</p><Link to={data.directoryPath}>Back to tenants</Link></main>;
  }
  if (status === "missing") return <main><h1>Tenant not found</h1><p role="alert">This tenant could not be found.</p><Link to={data.directoryPath}>Back to tenants</Link></main>;
  if (status === "denied") return <main><h1>Access unavailable</h1><p role="alert">Your role does not allow tenant editing.</p><Link to={data.directoryPath}>Back to tenants</Link></main>;
  if (status === "unavailable") return <main><h1>Tenant unavailable</h1><p role="alert">This tenant could not be loaded.</p><Link to={data.directoryPath}>Back to tenants</Link></main>;
  if (!detail) return <main><p role="status">Loading tenant…</p></main>;
  return <TenantEditForm tenantKey={tenantKey} initialName={detail.name} initialTimezone={detail.timezone}
    onCancel={() => void navigate(data.directoryPath)}
    onSave={async (input) => {
      try {
        await api.updateTenant(tenantKey, input);
        await navigate(data.directoryPath, { state: { tenantSaved: true } });
      } catch (error) {
        if (error instanceof NavigationError && error.status === 401) fail(error);
        throw error;
      }
    }} />;
}
