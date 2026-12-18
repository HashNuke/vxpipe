import { AccessBackLink } from "./AccessBackLink";
import { Button } from "../Button";
import { PageHeader } from "../PageHeader";
import { FormField, FormMessage } from "./FormField";
import { PermissionEditor } from "./PermissionEditor";
import { useState, type FormEvent } from "react";
import type { PermissionRow } from "./permissionRows";

export function RoleEditorView({
  roleName, protectedDescription, affectedUsers, canDelete, backHref, onBack,
  name, onName, rows, error, saved, pending, deleting, onSubmit, onDelete,
}: {
  roleName?: string;
  protectedDescription?: string;
  affectedUsers: number;
  canDelete: boolean;
  backHref: string;
  onBack: () => void;
  name: string;
  onName: (name: string) => void;
  rows: PermissionRow[];
  error?: string;
  saved: boolean;
  pending: boolean;
  deleting: boolean;
  onSubmit: (event: FormEvent) => void;
  onDelete: () => void;
}) {
  const [confirmDelete, setConfirmDelete] = useState(false);
  const existing = roleName !== undefined;
  const readOnly = protectedDescription !== undefined;
  return (
    <main className="access-page access-editor">
      <AccessBackLink path={backHref} onNavigate={onBack}>
        Back to roles
      </AccessBackLink>
      <PageHeader
        title={roleName ?? "Create role"}
        description={
          readOnly
            ? undefined
            : "Build a role from the actions your team needs."
        }
      />
      {readOnly ? (
        <FormMessage>
          {protectedDescription}{" "}
          This role cannot be changed or deleted.
        </FormMessage>
      ) : null}
      <form className="access-form" onSubmit={onSubmit}>
        <fieldset className="access-fieldset" disabled={pending || deleting}>
          <section className="access-section access-identity">
            <FormField
              label="Role name"
              required
              maxLength={80}
              value={name}
              onChange={(event) => onName(event.target.value)}
              readOnly={readOnly}
            />
          </section>
          <PermissionEditor rows={rows} />
          {!readOnly && existing ? (
            <p className="access-muted">
              Saving affects {affectedUsers}{" "}
              {affectedUsers === 1 ? "user" : "users"}. Their sessions will be
              signed out.
            </p>
          ) : null}
          {error ? <FormMessage error>{error}</FormMessage> : null}
          {saved ? <FormMessage>Role saved.</FormMessage> : null}
          {!readOnly ? (
            <div className="access-actions">
              <Button
                type="submit"
                className="access-primary"
                disabled={pending}
              >
                {pending ? "Saving…" : existing ? "Save role" : "Create role"}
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
      {existing && !readOnly ? (
        <section className="access-section access-role-delete">
          <div>
            <h2>Delete role</h2>
            <p className="access-muted">
              {affectedUsers
                ? "Reassign its users before deleting this role."
                : "This role has no assigned users."}
            </p>
          </div>
          {confirmDelete ? (
            <div className="access-actions">
              <Button
                type="button"
                disabled={!canDelete || pending || deleting}
                onClick={onDelete}
              >
                Confirm delete
              </Button>
              <Button
                type="button"
                variant="ghost"
                disabled={deleting}
                onClick={() => setConfirmDelete(false)}
              >
                Keep role
              </Button>
            </div>
          ) : (
            <Button
              type="button"
              disabled={!canDelete || pending}
              onClick={() => setConfirmDelete(true)}
            >
              Delete role
            </Button>
          )}
        </section>
      ) : null}
    </main>
  );
}
