import type { PageState, Theme } from "./types";

export function authenticationFixture(initialPath: string, state: PageState | "empty", theme: Theme) {
  const status: PageState = initialPath.startsWith("/auth/") && state !== "empty" ? state : "ready";
  return {
    status,
    theme,
    recoveryHref: `./iframe.html?id=vxpipe-console-authentication-sign-in--recovery&viewMode=story&args=theme:${theme}`,
  };
}
