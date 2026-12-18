import type { ComponentProps } from "react";
import { AccessFrame } from "./AccessFrame";
import { AuthPage } from "./AuthPage";
import { FormMessage } from "./FormField";
import type { PageState, Theme } from "./types";

export function AuthenticationView({ status, notice, theme, ...form }: {
  status: PageState;
  notice?: string;
  theme?: Theme;
} & Omit<ComponentProps<typeof AuthPage>, "configureUrl" | "unavailable">) {
  return (
    <AccessFrame theme={theme}>
      {status === "loading" ? <main className="access-auth" role="status">Loading…</main> : (
        <>
          {notice && <div className="access-notice"><FormMessage>{notice}</FormMessage></div>}
          <AuthPage key={form.mode} {...form} configureUrl unavailable={status === "unavailable"} />
        </>
      )}
    </AccessFrame>
  );
}
