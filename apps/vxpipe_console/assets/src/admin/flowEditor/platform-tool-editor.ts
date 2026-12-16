import { createContext, type ComponentType } from "react";
import type { InspectorProps } from "./inspectorTypes";

export type PlatformToolEditorProps = InspectorProps & { participantKey: string; onClose: () => void };
export const PlatformToolEditor = createContext<{
  tool: string;
  description: string;
  preview: (participantKey: string) => string | undefined;
  Editor: ComponentType<PlatformToolEditorProps>;
} | null>(null);
