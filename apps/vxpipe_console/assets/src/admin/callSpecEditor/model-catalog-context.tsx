import { createContext } from "react";
import type { ModelCatalogClient } from "./model-catalog-client";

/** Editor-session model catalog client. Capability fields fetch provider and model lists on demand; the client memoizes them. */
export const ModelCatalogClientContext = createContext<ModelCatalogClient | null>(null);
