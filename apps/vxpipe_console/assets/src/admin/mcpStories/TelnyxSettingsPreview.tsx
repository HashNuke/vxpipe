import type { ReactNode } from "react";
import { TelnyxSettings } from "../TelnyxSettings";
import type { SipSettings } from "./sipFixtures";

let nextPreviewLogin = 0;

export function TelnyxSettingsPreview({ settings, children, onClose }: {
  settings: SipSettings; children: ReactNode; onClose: () => void;
}) {
  const { logins, initial, onChange } = settings;
  return <TelnyxSettings onClose={onClose} settings={{ logins, initial, preview: true,
    onChange(change, done) {
      // Preview data is in memory only. Discard the password.
      if ("remove" in change) onChange(logins.filter(item => item.id !== change.id));
      else if (!change.id) onChange([...logins, { id: `preview-${++nextPreviewLogin}`, username: change.username, flows: 0 }]);
      done();
    },
  }}>{children}</TelnyxSettings>;
}
