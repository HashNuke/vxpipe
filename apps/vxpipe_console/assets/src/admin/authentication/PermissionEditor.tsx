import type { PermissionRow } from "./permissionRows";
import type { Scope } from "./types";

export function PermissionEditor({ rows }: { rows: PermissionRow[] }) {
  return (
    <section className="access-section" aria-label="Role permissions">
      <h2 className="access-permissions-heading">Permissions</h2>
      <p className="access-muted">
        Choose actions, then where they apply. Write access includes read
        access.
      </p>
      <div className="access-permissions">
        {rows.map((group) => (
          <div className="access-permission-row" key={group.resource}>
            <div>
              <strong>{group.label}</strong>
              <p className="access-muted">{group.detail}</p>
            </div>
            <div className="access-permission-actions">
              {group.actions.map(({ label, checked, title, onToggle, scope, onScope }) => (
                <div className="access-permission-action" key={label}>
                  <label>
                    <input
                      type="checkbox"
                      aria-label={`${label} ${group.label}`}
                      checked={checked}
                      disabled={!onToggle}
                      title={title}
                      onChange={(event) => onToggle?.(event.target.checked)}
                    />
                    {label}
                  </label>
                  {scope ? (
                    <select
                      aria-label={`${label} scope for ${group.label}`}
                      value={scope}
                      disabled={!onScope}
                      onChange={(event) => onScope?.(event.target.value as Scope)}
                    >
                      <option value="assigned_tenants">Assigned tenants</option>
                      <option value="all_tenants">All tenants</option>
                    </select>
                  ) : null}
                </div>
              ))}
            </div>
          </div>
        ))}
      </div>
    </section>
  );
}
