import { useContext, type ReactNode } from "react";
import { LogOut } from "lucide-react";
import { AdminLayoutContext } from "../AdminLayoutContext";
import { AdminShell } from "../AdminShell";
import { Button } from "../Button";
import type { accountLinks } from "./accountLinks";
import type { Navigate, Theme } from "./types";
export function AccessFrame({
  children,
  email,
  links = [],
  path,
  onNavigate,
  onLogout,
  theme = "dark",
}: {
  children: ReactNode;
  email?: string;
  links?: ReturnType<typeof accountLinks>;
  path?: string;
  onNavigate?: Navigate;
  onLogout?: () => void;
  theme?: Theme;
}) {
  const embedded = useContext(AdminLayoutContext);
  return (
    <AdminShell
      theme={theme}
      headerActions={
        email !== undefined ? (
          <div className="access-session">
            <a
              href="/account"
              onClick={(event) => {
                event.preventDefault();
                onNavigate?.("/account");
              }}
            >
              {email}
            </a>
            <Button
              type="button"
              variant="ghost"
              aria-label="Sign out"
              onClick={onLogout}
            >
              <LogOut size={16} aria-hidden />
            </Button>
          </div>
        ) : undefined
      }
    >
      {email !== undefined && !embedded ? (
        <nav className="access-nav" aria-label="Account administration">
          {links.map((link) => (
            <a
              key={link.path}
              href={link.path}
              aria-current={path?.startsWith(link.path) ? "page" : undefined}
              onClick={(event) => {
                event.preventDefault();
                onNavigate?.(link.path);
              }}
            >
              <link.icon size={16} aria-hidden />
              {link.label}
            </a>
          ))}
        </nav>
      ) : null}
      <div className="access-ui">{children}</div>
    </AdminShell>
  );
}
