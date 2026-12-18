import { useEffect, useState } from "react";
import { adminStoryHref } from "../adminStoryHref";
import { adminStoryPath } from "../adminStoryRoute";
import type { Theme } from "../authentication/types";

export function useEditorStoryExit(tenantKey: string, theme: Theme) {
  const [destination, onNavigate] = useState<string>();
  // Leave the editor tree first so its beforeunload guard has been removed.
  useEffect(() => {
    if (destination) window.location.assign(destination);
  }, [destination]);
  return {
    leaving: Boolean(destination),
    links: {
      backHref: adminStoryHref(adminStoryPath({ page: "flows", tenantKey }), theme),
      servicesHref: adminStoryHref(adminStoryPath({ page: "services", tenantKey }), theme),
      onNavigate,
    },
  };
}
