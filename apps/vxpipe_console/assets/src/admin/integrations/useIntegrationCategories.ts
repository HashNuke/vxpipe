import { useCallback, useEffect, useRef, useState } from "react";
import { parseCategories, type IntegrationCategory } from "./inventoryApi";
import type { IntegrationFetch } from "./useInventory";

export function useIntegrationCategories(prefix: string, categoryMode: "cached" | "browse" | null,
  fetchImpl: IntegrationFetch, onSessionExpired: () => void) {
  const [categories, setCategories] = useState<IntegrationCategory[]>([]);
  const [categoriesFailed, setCategoriesFailed] = useState(false);
  const categoryRequest = useRef<AbortController | null>(null);
  const [loadingCategories, setLoadingCategories] = useState(false);
  const loadCategories = useCallback(async (mode: "cached" | "browse" | "refresh") => {
    categoryRequest.current?.abort();
    const controller = new AbortController();
    categoryRequest.current = controller;
    setLoadingCategories(mode !== "cached");
    setCategoriesFailed(false);
    try {
      const response = await fetchImpl(`${prefix}/integrations/categories`, {
        credentials: "same-origin", signal: controller.signal,
        headers: { accept: "application/json", "x-directory-mode": mode },
      });
      if (controller.signal.aborted) return;
      if (response.status === 401) { onSessionExpired(); return; }
      if (!response.ok) throw new Error("categories unavailable");
      const result = parseCategories(await response.json());
      if (!controller.signal.aborted) setCategories(result);
    } catch {
      if (!controller.signal.aborted) setCategoriesFailed(true);
    } finally {
      if (!controller.signal.aborted) setLoadingCategories(false);
    }
  }, [prefix, fetchImpl, onSessionExpired]);

  useEffect(() => {
    if (categoryMode === null) return;
    void loadCategories(categoryMode);
    return () => categoryRequest.current?.abort();
  }, [categoryMode, loadCategories]);

  return { categories, categoriesFailed, loadingCategories, refreshCategories: () => loadCategories("refresh") };
}
