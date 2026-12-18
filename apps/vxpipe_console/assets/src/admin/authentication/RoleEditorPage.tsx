import { RoleEditorView } from "./RoleEditorView";
import { permissionRows } from "./permissionRows";
import { useState, type FormEvent } from "react";
import { operationalGrants } from "./access";
import type { Grant, Navigate, Role, SaveResult } from "./types";
export function RoleEditorPage({
  role,
  affectedUsers = 0,
  onSave,
  onDelete,
  backHref,
  onNavigate,
}: {
  role?: Role;
  affectedUsers?: number;
  onSave: (
    draft: Pick<Role, "name" | "grants">,
  ) => Promise<SaveResult>;
  onDelete?: () => Promise<SaveResult>;
  backHref?: string;
  onNavigate: Navigate;
}) {
  const [name, setName] = useState(role?.name ?? "");
  const [grants, setGrants] = useState<Grant[]>(
    role?.kind
      ? [
          ...operationalGrants("all_tenants"),
          ...[
            "platform_api_keys.read",
            ...(role.kind === "superadmin" ? ["platform_api_keys.write"] : []),
            "platform_services.read",
            "platform_services.write",
            "users.read",
            "diagnostics.read",
          ].map((permission) => ({
            permission,
            scope: "installation" as const,
          })),
        ]
      : (role?.grants ?? []),
  );
  const [error, setError] = useState<string>();
  const [saved, setSaved] = useState(false);
  const [pending, setPending] = useState(false);
  const [deleting, setDeleting] = useState(false);
  async function submit(event: FormEvent) {
    event.preventDefault();
    if (role?.kind || pending || deleting) return;
    setPending(true);
    try {
      const result = await onSave({
        name: name.trim(),
        grants,
      });
      setError(result.error);
      setSaved(!result.error);
    } catch {
      setError("Role could not be saved. Your edits are still here.");
    } finally {
      setPending(false);
    }
  }

  return (
    <RoleEditorView
      roleName={role?.name}
      protectedDescription={role?.kind === "superadmin"
        ? "Can manage members, Admins and Superadmins."
        : role?.kind ? "Can manage members. Admin and Superadmin accounts are read-only." : undefined}
      affectedUsers={affectedUsers}
      canDelete={!!role && !role.kind && affectedUsers === 0}
      backHref={backHref ?? "/roles"}
      onBack={() => onNavigate("/roles")}
      name={name}
      onName={setName}
      rows={permissionRows(grants, role?.kind ? undefined : setGrants)}
      error={error}
      saved={saved}
      pending={pending}
      deleting={deleting}
      onSubmit={submit}
      onDelete={async () => {
        if (!role || role.kind || affectedUsers > 0 || pending || deleting || !onDelete) return;
        setDeleting(true);
        setSaved(false);
        try {
          const result = await onDelete();
          setError(result.error);
        } catch {
          setError("Role could not be deleted. Try again.");
        } finally {
          setDeleting(false);
        }
      }}
    />
  );
}
