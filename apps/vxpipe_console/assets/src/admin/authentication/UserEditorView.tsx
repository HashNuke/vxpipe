import { AccessBackLink } from "./AccessBackLink";
import { KeyRound } from "lucide-react";
import { Button } from "../Button";
import { PageHeader } from "../PageHeader";
import { FormField, FormMessage } from "./FormField";
import { PasswordFields } from "./PasswordFields";
import { RoleSelect } from "./RoleSelect";
import { TenantAccessEditor } from "./TenantAccessEditor";
import type { FormEvent } from "react";
import { shouldInterceptNavigation } from "../shouldInterceptNavigation";
import type { Membership, Role, Tenant } from "./types";
import type { TenantAccessDisplay } from "./userEditorDisplay";

export function UserEditorView({
  accountEmail, backHref, resetHref, onBack, onReset, editable, pending, error, notice, onSubmit,
  email, onEmail, password, confirmation, onPassword, onConfirmation, enabled, onEnabled,
  roles, roleId, onRole, roleState, onRetry, access, accessReadOnly, tenants, memberships, onMemberships,
}: {
  accountEmail?: string;
  backHref?: string;
  resetHref?: string;
  onBack: () => void;
  onReset: () => void;
  editable: boolean;
  pending: boolean;
  error?: string;
  notice?: string;
  onSubmit: (event: FormEvent) => void;
  email: string;
  onEmail: (value: string) => void;
  password: string;
  confirmation: string;
  onPassword: (value: string) => void;
  onConfirmation: (value: string) => void;
  enabled: boolean;
  onEnabled: (value: boolean) => void;
  roles: Pick<Role, "id" | "name">[];
  roleId: string;
  onRole: (value: string) => void;
  roleState: "loading" | "ready" | "unavailable";
  onRetry: () => void;
  access?: TenantAccessDisplay;
  accessReadOnly: boolean;
  tenants: Tenant[];
  memberships: Membership[];
  onMemberships: (value: Membership[]) => void;
}) {
  const existing = accountEmail !== undefined;
  const roleReady = roleState === "ready";
  return (
    <main className="access-page access-editor">
      <AccessBackLink href={backHref} path="/users" onNavigate={onBack}>
        Back to users
      </AccessBackLink>
      <PageHeader
        title={existing ? "User details" : "Create user"}
        description={
          existing ? accountEmail : "Set up an account and choose where it can work."
        }
      />
      {!access ? (
        <FormMessage error>This account's role is unavailable. Reload and try again.</FormMessage>
      ) : null}
      {!editable && access ? (
        <FormMessage>This account is read-only for your role.</FormMessage>
      ) : null}
      {access ? (
      <form onSubmit={onSubmit} className="access-form">
        <fieldset disabled={pending} className="access-fieldset">
          <section className="access-section access-identity">
            <FormField
              label="Email"
              type="email"
              autoComplete="off"
              required
              value={email}
              onChange={(event) => onEmail(event.target.value)}
              readOnly={!editable}
              hint="Used to sign in. No email will be sent."
            />
            {!existing ? (
              <PasswordFields
                password={password}
                confirmation={confirmation}
                onPassword={onPassword}
                onConfirmation={onConfirmation}
              />
            ) : null}
            <RoleSelect
              roles={roles}
              value={roleId}
              onChange={onRole}
              readOnly={!editable}
            />
            {existing ? (
              <div className="access-field">
                <label htmlFor="user-status">Account status</label>
                {editable ? (
                  <select
                    id="user-status"
                    value={enabled ? "active" : "disabled"}
                    onChange={(event) =>
                      onEnabled(event.target.value === "active")
                    }
                  >
                    <option value="active">Active</option>
                    <option value="disabled">Disabled</option>
                  </select>
                ) : (
                  <p>{enabled ? "Active" : "Disabled"}</p>
                )}
              </div>
            ) : null}
          </section>
          <TenantAccessEditor
            access={access}
            tenants={tenants}
            value={memberships}
            onChange={onMemberships}
            readOnly={accessReadOnly}
          />
          {!roleReady ? (
            roleState === "unavailable" ? (
              <FormMessage error>
                The selected role could not be loaded. Retry before saving.
                <Button type="button" onClick={onRetry}>Retry role details</Button>
              </FormMessage>
            ) : <p role="status">Loading role details…</p>
          ) : null}
          {notice ? <FormMessage>{notice}</FormMessage> : null}
          {error ? <FormMessage error>{error}</FormMessage> : null}
          {editable ? (
            <div className="access-actions">
              <Button
                type="submit"
                className="access-primary"
                disabled={pending || !roleReady}
              >
                {pending ? "Saving…" : existing ? "Save changes" : "Create user"}
              </Button>
              <Button
                type="button"
                variant="ghost"
                onClick={onBack}
              >
                Cancel
              </Button>
            </div>
          ) : null}
        </fieldset>
      </form>
      ) : null}
      {resetHref && editable ? (
        <section className="access-section access-security">
          <div>
            <h2>Password</h2>
            <p className="access-muted">
              Set a replacement password and sign out existing sessions.
            </p>
          </div>
          <a
            className="access-link-button"
            href={resetHref}
            onClick={(event) => {
              if (!shouldInterceptNavigation(event)) return;
              event.preventDefault();
              onReset();
            }}
          >
            <KeyRound size={16} aria-hidden />
            Reset password
          </a>
        </section>
      ) : null}
    </main>
  );
}
