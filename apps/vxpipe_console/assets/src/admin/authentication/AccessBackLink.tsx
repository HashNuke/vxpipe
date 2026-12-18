import { ArrowLeft } from "lucide-react";
import { shouldInterceptNavigation } from "../shouldInterceptNavigation";
import type { Navigate } from "./types";

export function AccessBackLink({ href, path, onNavigate, children }: {
  href?: string;
  path: string;
  onNavigate: Navigate;
  children: string;
}) {
  return (
    <a
      className="access-back"
      href={href ?? path}
      onClick={(event) => {
        if (!shouldInterceptNavigation(event)) return;
        event.preventDefault();
        onNavigate(path);
      }}
    >
      <ArrowLeft size={16} aria-hidden />
      {children}
    </a>
  );
}
