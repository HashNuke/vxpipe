import { Pagination } from "../Pagination";
import { Plus, ChevronRight } from "lucide-react";
import { Button } from "../Button";
import { RoleBadge } from "./RoleBadge";
import { PageNotice } from "../PageNotice";
import { shouldInterceptNavigation } from "../shouldInterceptNavigation";
import type { RoleDirectory } from "./roleDirectory";

export function RolesPage(props: { state: "loading" | "unavailable" } | { state: "ready"; directory: RoleDirectory }) {
  if (props.state !== "ready") {
    return props.state === "loading" ? (
      <main className="access-page" role="status">Loading roles…</main>
    ) : (
      <main className="access-page">
        <PageNotice kind="unavailable" title="Roles unavailable" message="Roles could not be loaded. Try again shortly." />
      </main>
    );
  }
  const { rows, onCreate, pagination } = props.directory;
  return (
    <main className="access-page">
      <div className="access-page-heading">
        <div><h1>Roles</h1></div>
        <Button
          className="access-primary"
          onClick={onCreate}
        >
          <Plus size={16} aria-hidden />
          Create role
        </Button>
      </div>
      <div className="access-role-list">
        {rows.map(role => (
          <a
            key={role.id}
            href={role.href}
            onClick={(event) => {
              if (!shouldInterceptNavigation(event)) return;
              event.preventDefault();
              role.open();
            }}
          >
            <div>
              <RoleBadge role={role} />
            </div>
            <span className="access-muted">
              {typeof role.count === "number" ? `Users: ${role.count}` : "Users: see details"}
            </span>
            <span className="access-role-kind">
              {role.kind ? "Built-in · protected" : "Custom role"}
            </span>
            <ChevronRight size={16} aria-hidden />
          </a>
        ))}
      </div>
      {pagination ? (
        <Pagination
          ariaLabel="Role pagination"
          pagination={pagination}
          onPrevious={pagination.onPrevious}
          onNext={pagination.onNext}
        />
      ) : null}
    </main>
  );
}
