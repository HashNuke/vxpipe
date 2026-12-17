import { createContext, useContext, useLayoutEffect } from "react";

export const narrowViewport = () => window.innerWidth < 1024;
export const InspectorViewport = createContext<((narrow?: boolean) => void) | null>(null);

// Switching between the sidebar and the phone sheet remounts the inspector.
// Let a dialog finish before switching so a one-time credential isn't lost.
export function useKeepInspectorMounted() {
  const pin = useContext(InspectorViewport);
  useLayoutEffect(() => {
    pin?.(narrowViewport());
    return () => pin?.();
  }, [pin]);
}
