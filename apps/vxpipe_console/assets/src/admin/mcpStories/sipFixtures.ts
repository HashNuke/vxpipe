import type { SipSettings } from "../TelnyxSettings";
import type { SipLogin } from "../sipCredentials";
export type { SipLogin };
export type SipPreview = "saved" | "empty" | "add";

export const demoSipLogins: SipLogin[] = [
  { id: "support", username: "demoSupport", flows: 2 },
  { id: "sales", username: "demoSales", flows: 0 },
];

let nextPreviewLogin = 0;

export function sipSettingsFixture(
  { requiresTenant, logins }: { requiresTenant: boolean; logins: SipLogin[] },
  onChange: (items: SipLogin[]) => void,
): SipSettings {
  return {
    requiresTenant,
    logins: requiresTenant ? [] : logins,
    onChange(change, done) {
      // Only the username is retained. Password edits never leave the form.
      if ("remove" in change) onChange(logins.filter(item => item.id !== change.id));
      else if (!change.id) onChange([...logins, { id: `preview-${++nextPreviewLogin}`, username: change.username, flows: 0 }]);
      done();
    },
  };
}
