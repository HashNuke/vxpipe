import { Plus, Search } from "lucide-react";
import { Button } from "../Button";
import { Pagination } from "../Pagination";
import { PageNotice } from "../PageNotice";
import { Table, TableBody, TableCell, TableHead, TableHeader, TableRow } from "../components/ui/table";
import { RoleBadge } from "./RoleBadge";
import { shouldInterceptNavigation } from "../shouldInterceptNavigation";
import type { UserDirectory } from "./userDirectory";

export function UsersPage(props: { state: "loading" } | { state: "unavailable" } | { state: "ready"; directory: UserDirectory }) {
  if (props.state === "loading") {
    return <main className="access-page" role="status">Loading users…</main>;
  }
  if (props.state === "unavailable") {
    return (
      <main className="access-page">
        <PageNotice
          kind="unavailable"
          title="Users unavailable"
          message="The directory could not be loaded. Try again shortly."
        />
      </main>
    );
  }
  const { directory } = props;
  const { rows, search, roleId, roles, onCreate } = directory;
  return (
    <main className="access-page">
      <div className="access-page-heading">
        <h1>Users</h1>
        {onCreate ? (
          <Button
            className="access-primary ml-auto"
            type="button"
            onClick={onCreate}
          >
            <Plus size={16} aria-hidden />
            Create user
          </Button>
        ) : null}
      </div>
      <div className="access-filters">
        <label className="access-search">
          <Search size={16} aria-hidden />
          <input
            aria-label="Search users"
            type="search"
            placeholder="Search by email…"
            value={search}
            onChange={(event) => directory.onSearch(event.target.value)}
          />
        </label>
        <label className="access-filter-label">
          Role
          <select
            aria-label="Filter by role"
            value={roleId}
            onChange={(event) => directory.onRole(event.target.value)}
          >
            <option value="">All roles</option>
            {roles.map((role) => (
              <option key={role.id} value={role.id}>
                {role.name}
              </option>
            ))}
          </select>
        </label>
      </div>
      {directory.unknownRole ? (
        <PageNotice
          kind="unavailable"
          title="Unknown role filter"
          message="Choose a current role or clear the filter."
        />
      ) : rows.length === 0 ? (
        <PageNotice
          kind="empty"
          title="No users found"
          message="Try a different email or role filter."
        />
      ) : (
        <>
          <Table className="access-directory" aria-label="Users">
            <TableHeader className="access-table-head">
              <TableRow className="access-user-row">
                <TableHead>Email</TableHead>
                <TableHead>Role</TableHead>
                <TableHead>Tenant access</TableHead>
                <TableHead>Status</TableHead>
              </TableRow>
            </TableHeader>
            <TableBody>
              {rows.map((user) => (
                <TableRow className="access-user-row" key={user.id}>
                  <TableCell>
                    <a
                      className="access-user-link"
                      href={user.href}
                      onClick={(event) => {
                        if (!shouldInterceptNavigation(event)) return;
                        event.preventDefault();
                        user.onOpen();
                      }}
                    >
                      {user.email}
                    </a>
                  </TableCell>
                  <TableCell>
                    <RoleBadge role={user.role} />
                  </TableCell>
                  <TableCell className="access-muted">
                    {user.summary}
                  </TableCell>
                  <TableCell className={user.enabled ? "access-status" : "access-muted"}>
                    {user.enabled ? "Active" : "Disabled"}
                  </TableCell>
                </TableRow>
              ))}
            </TableBody>
          </Table>
          <Pagination
            ariaLabel="User pages"
            pagination={directory.pagination}
            onPrevious={directory.onPrevious}
            onNext={directory.onNext}
          />
        </>
      )}
    </main>
  );
}
