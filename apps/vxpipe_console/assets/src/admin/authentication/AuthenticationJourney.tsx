import { errorMessage } from "./authenticationApi";
import { AccessStatus } from "./AccessStatus";
import { accountStatus, passwordChangedNotice } from "./accountMessages";
import { authenticationFixture } from "./authenticationFixture";
import { useCallback, useEffect, useState, type ReactNode } from "react";
import { NavigationDenied } from "../navigation/NavigationDenied";
import { platformAllowsPath } from "../navigation/navigationContext";
import { navigationItems } from "../navigation/navigationPolicy";
import { AccessDenied } from "./AccessDenied";
import { AccountPage } from "./AccountPage";
import { ConnectedClientsView } from "./ConnectedClientsView";
import { useConnectedClientsFixture, type ConnectionsScenario } from "./connectedClientsFixture";
import { AuthenticationView } from "./AuthenticationView";
import { DiagnosticsSettingsFixture, type DiagnosticsScenario } from "./DiagnosticsSettingsFixture";
import { AccessFrame } from "./AccessFrame";
import { ResetPasswordPage } from "./ResetPasswordPage";
import { RoleEditorPage } from "./RoleEditorPage";
import { roleDirectory } from "./roleDirectory";
import { RolesPage } from "./RolesPage";
import { UserEditorPage } from "./UserEditorPage";
import { userDirectory } from "./userDirectory";
import { UsersPage } from "./UsersPage";
import { canManageUser, canReadUsers, hasAssignedGrants } from "./access";
import { roles as seedRoles, tenants, users as seedUsers } from "./fixtures";
import type { PageState, Role, Theme, User } from "./types";

export type Actor = "superadmin" | "admin" | "member";
const actorIndex = { superadmin: 0, admin: 1, member: 4 };
export function AuthenticationJourney({
  actor = "superadmin",
  initialPath = "/users",
  theme = "dark",
  state = "ready",
  saveBehavior = "success",
  followLocation = true,
  initialPublicUrl = "https://calls.example.test",
  setupProof,
  connectionsScenario = "connected",
  diagnosticsScenario,
  renderFrame,
}: {
  actor?: Actor;
  initialPath?: string;
  theme?: Theme;
  state?: PageState;
  saveBehavior?: "success" | "failure" | "pending";
  followLocation?: boolean;
  initialPublicUrl?: string;
  setupProof?: string;
  connectionsScenario?: ConnectionsScenario;
  diagnosticsScenario?: DiagnosticsScenario;
  renderFrame: (children: ReactNode, path: string, session: { user?: User; role?: Role; navigate: (path: string) => void; logout: () => void }) => ReactNode;
}) {
  const [roles, setRoles] = useState<Role[]>(structuredClone(seedRoles));
  const loadRole = useCallback(async (id: string) => roles.find(role => role.id === id) ?? null, [roles]);
  const connections = useConnectedClientsFixture(connectionsScenario);
  const [users, setUsers] = useState<User[]>(
    initialPath === "/auth/setup" ? [] : structuredClone(seedUsers),
  );
  const [actorId, setActorId] = useState<string | null>(
    initialPath.startsWith("/auth/") ? null : seedUsers[actorIndex[actor]].id,
  );
  const [location, setLocation] = useState(() =>
    followLocation && /^#\/(users|roles|account)([/?]|$)/.test(window.location.hash)
      ? window.location.hash.slice(1)
      : initialPath,
  );
  const [notice, setNotice] = useState<string>();
  const [publicUrl, setPublicUrl] = useState(initialPublicUrl);
  useEffect(() => {
    const update = () => {
      const hash = window.location.hash;
      if (!hash) setLocation(initialPath);
      else if (hash.startsWith("#/")) setLocation(hash.slice(1));
    };
    window.addEventListener("popstate", update);
    window.addEventListener("hashchange", update);
    return () => {
      window.removeEventListener("popstate", update);
      window.removeEventListener("hashchange", update);
    };
  }, [initialPath]);
  function managementHref(path: string) {
    return `?id=vxpipe-console-users-management-journey--superadmin&viewMode=story&args=actor:${actor};theme:${theme}#${path}`;
  }
  function navigate(path: string) {
    window.history.pushState({}, "", `#${path}`);
    setLocation(path);
    setNotice(undefined);
  }
  async function result() {
    if (saveBehavior === "pending")
      return new Promise<string | undefined>(() => undefined);
    await Promise.resolve();
    return saveBehavior === "failure"
      ? "Changes could not be saved. Try again. Your previous settings are unchanged."
      : undefined;
  }
  const route = new URL(location, "http://storybook.invalid");
  const path = route.pathname;
  useEffect(() => {
    window.scrollTo({ top: 0, behavior: "instant" });
  }, [path]);
  const currentUser = users.find((user) => user.id === actorId);
  const currentRole = roles.find((role) => role.id === currentUser?.roleId);
  const session = { user: currentUser, role: currentRole, navigate, logout: () => { setActorId(null); navigate("/auth/login"); } };
  if (currentUser && currentRole && !platformAllowsPath(navigationItems(currentRole, currentUser).platform, path)) {
    return renderFrame(
      <NavigationDenied onRetry={() => setRoles(current => [...current])} />,
      path,
      session,
    );
  }
  const denied = <AccessDenied />;
  let page;
  if (
    path === "/auth/setup" ||
    path === "/auth/login" ||
    path === "/auth/recover" ||
    !currentUser ||
    !currentRole
  ) {
    const setup = path === "/auth/setup";
    const recover = path === "/auth/recover";
    return (
      <AuthenticationView
        {...authenticationFixture(initialPath, state, theme)}
        notice={notice}
        initialPublicUrl={publicUrl}
        mode={setup ? "setup" : recover ? "recover" : "login"}
        completed={setup && users.length > 0}
        proofRequired={setup && !!setupProof}
        onSubmit={async (email, password, proof, url) => {
          const error = await result();
          if (error) return { error };
          if (!password) return { error: "Enter your password." };
          if (setup) {
            if (setupProof && proof !== setupProof) return { error: errorMessage(403, "invalid_proof") };
            const owner: User = {
              id: crypto.randomUUID(),
              email,
              roleId: roles[0].id,
              enabled: true,
              memberships: [],
            };
            setUsers([owner]);
            setActorId(owner.id);
            setPublicUrl(url ?? "");
          } else {
            const user = users.find(
              (item) =>
                item.email.toLowerCase() === email.toLowerCase() &&
                (recover ? roles.find((role) => role.id === item.roleId)?.kind === "superadmin" : item.enabled),
            );
            if (!user) return { error: "Email or password is incorrect." };
            setActorId(user.id);
          }
          navigate(setup ? "/platform/installation" : "/account");
          return {};
        }}
      />
    );
  } else if (path === "/platform/installation") {
    page = <DiagnosticsSettingsFixture behavior={saveBehavior} state={state}
      scenario={diagnosticsScenario} roleKind={currentRole.kind} initialPublicUrl={publicUrl} />;
  } else if (path === "/account/connections") {
    page = <ConnectedClientsView {...connections} headingLevel={1} />;
  } else if (path === "/account") {
    page = initialPath.split("?")[0] === "/account" && state !== "ready" ? <AccessStatus unavailable={state === "unavailable"} {...accountStatus} /> : (
      <AccountPage
        key={currentUser.id}
        initialEmail={currentUser.email}
        role={{ kind: currentRole.kind, name: currentRole.name }}
        onSave={async (email, _currentPassword, newPassword) => {
          const error = await result();
          if (error) return { error };
          if (
            users.some(
              (user) =>
                user.id !== currentUser.id &&
                user.email.toLowerCase() === email.toLowerCase(),
            )
          )
            return { error: "That email is already used by another account." };
          setUsers(
            users.map((user) =>
              user.id === currentUser.id ? { ...user, email } : user,
            ),
          );
          if (newPassword) {
            setActorId(null);
            navigate("/auth/login");
            setNotice(passwordChangedNotice);
          }
          return {};
        }}
      />
    );
  } else if (path === "/users") {
    page = canReadUsers(currentRole) ? (
      state !== "ready" ? <UsersPage state={state} /> : (
        <UsersPage state="ready" directory={userDirectory({
          users, roles, actorRole: currentRole, query: route.searchParams,
          onQuery: query => navigate(`/users${query.size ? `?${query}` : ""}`),
          onNavigate: navigate, hrefFor: managementHref,
        })} />
      )
    ) : (
      denied
    );
  } else if (path.startsWith("/users/")) {
    const targetId = path.split("/")[2];
    const creating = targetId === "new";
    const target = users.find((user) => user.id === targetId);
    const targetRole = roles.find((role) => role.id === target?.roleId);
    if (
      (!creating && (!target || !targetRole)) ||
      !canReadUsers(currentRole) ||
      (creating && !currentRole.kind)
    )
      page = denied;
    else if (path.endsWith("/reset-password") && target && targetRole) {
      page = (
        <ResetPasswordPage
          key={target.id}
          canReset={canManageUser(currentRole, targetRole)}
          email={target.email}
          backHref={managementHref(`/users/${target.id}`)}
          onBack={() => navigate(`/users/${target.id}`)}
          onReset={async () => ({ error: await result() })}
        />
      );
    } else
      page = (
        <UserEditorPage
          backHref={managementHref("/users")}
          resetHref={target ? managementHref(`/users/${target.id}/reset-password`) : undefined}
          key={creating ? "new" : target!.id}
          actorRole={currentRole}
          roles={roles}
          loadRole={loadRole}
          tenants={tenants}
          user={target}
          onNavigate={navigate}
          onSave={async (draft) => {
            const nextRole = roles.find((role) => role.id === draft.roleId)!;
            if (!canManageUser(currentRole, targetRole ?? nextRole, nextRole))
              return { error: "Your role cannot make this account change." };
            if (
              users.some(
                (user) =>
                  user.id !== target?.id &&
                  user.email.toLowerCase() === draft.email.toLowerCase(),
              )
            )
              return {
                error: "That email is already used by another account.",
              };
            if (
              targetRole?.kind === "superadmin" &&
              (!draft.enabled || nextRole.kind !== "superadmin") &&
              users.filter(
                (user) =>
                  user.enabled &&
                  roles.find((role) => role.id === user.roleId)?.kind ===
                    "superadmin",
              ).length === 1
            )
              return {
                error:
                  "Keep at least one active Superadmin. Add another before changing this account.",
              };
            const error = await result();
            if (error) return { error };
            const updated = { ...draft, id: target?.id ?? crypto.randomUUID() };
            setUsers(
              creating
                ? [...users, updated]
                : users.map((user) =>
                    user.id === updated.id ? updated : user,
                  ),
            );
            if (target?.id === currentUser.id) {
              setActorId(null);
              navigate("/auth/login");
            } else if (creating) {
              navigate(`/users/${updated.id}`);
            }
            return {};
          }}
        />
      );
  } else if (path === "/roles") {
    const pageSize = 25;
    const requested = Number(route.searchParams.get("page"));
    const totalPages = Math.ceil(roles.length / pageSize);
    const number = Number.isSafeInteger(requested) && requested > 0 && requested <= totalPages ? requested : 1;
    const visible = roles.slice((number - 1) * pageSize, number * pageSize);
    page = !currentRole.kind ? denied : state !== "ready" ? <RolesPage state={state} /> : (
      <RolesPage state="ready" directory={roleDirectory({
        roles: visible,
        affectedUsers: Object.fromEntries(visible.map(role => [role.id, users.filter(user => user.roleId === role.id).length])),
        onNavigate: navigate, hrefFor: managementHref,
        pagination: { page: number, total: roles.length, total_pages: totalPages },
        onPage: next => navigate(next === 1 ? "/roles" : `/roles?page=${next}`),
      })} />
    );
  } else if (path.startsWith("/roles/")) {
    const id = path.split("/")[2];
    const role = roles.find((item) => item.id === id);
    page =
      !currentRole.kind || (id !== "new" && !role) ? (
        denied
      ) : (
        <RoleEditorPage
          backHref={managementHref("/roles")}
          key={id}
          role={role}
          affectedUsers={users.filter((user) => user.roleId === id).length}
          onNavigate={navigate}
          onSave={async (draft) => {
            if (role?.kind)
              return { error: "Built-in roles cannot be changed." };
            if (
              roles.some(
                (item) =>
                  item.id !== id &&
                  item.name.toLowerCase() === draft.name.toLowerCase(),
              )
            )
              return { error: "Choose a unique role name." };
            if (
              draft.grants.some((grant) =>
                /^users\..+\.write$/.test(grant.permission),
              )
            )
              return {
                error: "Account writes cannot be granted to a custom role.",
              };
            const error = await result();
            if (error) return { error };
            const updated: Role = {
              ...draft,
              id: role?.id ?? crypto.randomUUID(),
              kind: null,
            };
            setRoles(
              role
                ? roles.map((item) => (item.id === id ? updated : item))
                : [...roles, updated],
            );
            if (!hasAssignedGrants(updated))
              setUsers(
                users.map((user) =>
                  user.roleId === updated.id
                    ? { ...user, memberships: [] }
                    : user,
                ),
              );
            if (!role) navigate(`/roles/${updated.id}`);
            return {};
          }}
          onDelete={async () => {
            if (role?.kind || users.some((user) => user.roleId === id))
              return { error: "Reassign users before deleting this role." };
            const error = await result();
            if (error) return { error };
            setRoles(roles.filter((item) => item.id !== id));
            navigate("/roles");
            return {};
          }}
        />
      );
  } else page = denied;
  return renderFrame(
    <AccessFrame theme={theme}>{page}</AccessFrame>,
    path,
    session,
  );
}
