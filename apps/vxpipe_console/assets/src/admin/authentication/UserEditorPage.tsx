import { UserEditorView } from "./UserEditorView";
import { roleChoices, tenantAccessDisplay } from "./userEditorDisplay";
import { useEffect, useRef, useState, type FormEvent } from "react";
import { canManageUser, hasAssignedGrants, validatePassword } from "./access";
import type {
  Membership,
  Navigate,
  Role,
  SaveResult,
  Tenant,
  User,
} from "./types";
export type UserDraft = Omit<User, "id">;
export function UserEditorPage({
  actorRole,
  roles,
  tenants,
  user,
  onSave,
  backHref,
  resetHref,
  onNavigate,
  loadRole,
}: {
  actorRole: Role;
  roles: Role[];
  tenants: Tenant[];
  user?: User;
  onSave: (draft: UserDraft, password?: string) => Promise<SaveResult>;
  backHref?: string;
  resetHref?: string;
  onNavigate: Navigate;
  loadRole?: (id: string) => Promise<Role | null>;
}) {
  const [email, setEmail] = useState(user?.email ?? "");
  const [roleId, setRoleId] = useState(
    user?.roleId ?? roles.find((role) => hasAssignedGrants(role))?.id ?? roles.find((role) => !role.kind)?.id ?? roles.find((role) => canManageUser(actorRole, role))?.id ?? "",
  );
  const [memberships, setMemberships] = useState<Membership[]>(
    user?.memberships ?? [],
  );
  const [enabled, setEnabled] = useState(user?.enabled ?? true);
  const [password, setPassword] = useState("");
  const [confirmation, setConfirmation] = useState("");
  const [error, setError] = useState<string>();
  const [notice, setNotice] = useState<string>();
  const [pending, setPending] = useState(false);
  const [roleRead, setRoleRead] = useState<{
    id: string;
    phase: "loading" | "ready" | "unavailable";
    role: Role | null;
  }>({ id: roleId, phase: loadRole ? "loading" : "ready", role: null });
  const [roleRetry, setRoleRetry] = useState(0);
  const successfulRole = useRef(roleId);
  useEffect(() => {
    if (!loadRole) return;
    let active = true;
    loadRole(roleId).then((detail) => {
      if (!active) return;
      if (detail && detail.id !== roleId) throw new Error("Invalid role response");
      if (detail && successfulRole.current !== roleId) {
        setMemberships(roleId === user?.roleId ? user.memberships : []);
      }
      successfulRole.current = roleId;
      setRoleRead({ id: roleId, phase: "ready", role: detail });
    }).catch(() => {
      if (active) setRoleRead({ id: roleId, phase: "unavailable", role: null });
    });
    return () => { active = false; };
  }, [loadRole, roleId, roleRetry, user]);
  const currentRead = roleRead.id === roleId ? roleRead : null;
  const roleReady = !loadRole || currentRead?.phase === "ready";
  const limitedRole = !!loadRole && !currentRead?.role;
  const role = currentRead?.role ?? roles.find((item) => item.id === roleId);
  const original = roles.find((item) => item.id === user?.roleId) ?? role;
  const editable = !!role && !!original && canManageUser(actorRole, original, role);
  async function submit(event: FormEvent) {
    event.preventDefault();
    setNotice(undefined);
    if (!editable || !role || !roleReady) return;
    const problem = !user
      ? validatePassword(password, confirmation)
      : undefined;
    if (problem) {
      setError(problem);
      return;
    }
    setPending(true);
    try {
      const result = await onSave(
        {
          email: email.trim(),
          roleId,
          enabled,
          memberships: limitedRole ? user?.memberships ?? [] : hasAssignedGrants(role) ? memberships : [],
        },
        user ? undefined : password,
      );
      setError(result.error);
      if (!result.error)
        setNotice("Changes saved. Updated access applies on the next sign-in.");
    } catch {
      setError(
        "Changes could not be saved. Your edits are still here. Try again.",
      );
    } finally {
      setPending(false);
      if (!user) {
        setPassword("");
        setConfirmation("");
      }
    }
  }

  const resetPath = user ? `/users/${user.id}/reset-password` : undefined;
  return (
    <UserEditorView
      accountEmail={user?.email}
      backHref={backHref}
      resetHref={resetHref ?? resetPath}
      onBack={() => onNavigate("/users")}
      onReset={() => { if (resetPath) onNavigate(resetPath); }}
      editable={editable}
      pending={pending}
      error={error}
      notice={notice}
      onSubmit={submit}
      email={email}
      onEmail={setEmail}
      password={password}
      confirmation={confirmation}
      onPassword={setPassword}
      onConfirmation={setConfirmation}
      enabled={enabled}
      onEnabled={setEnabled}
      roles={roleChoices(actorRole, roles, editable)}
      roleId={roleId}
      onRole={(value) => {
        setRoleId(value);
        if (!loadRole) setMemberships(value === user?.roleId ? user.memberships : []);
        setNotice("Role changed. Review tenant access before saving.");
      }}
      roleState={roleReady ? "ready" : currentRead?.phase ?? "loading"}
      onRetry={() => {
        setRoleRead({ id: roleId, phase: "loading", role: null });
        setRoleRetry(value => value + 1);
      }}
      access={role ? tenantAccessDisplay(role) : undefined}
      accessReadOnly={!editable || !roleReady || limitedRole}
      tenants={tenants}
      memberships={memberships}
      onMemberships={setMemberships}
    />
  );
}
