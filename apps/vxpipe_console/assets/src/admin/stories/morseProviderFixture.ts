import { setupProviders } from "../setupCatalog";
import type { ModelCatalog } from "../modelCatalog";

// The preview has no installation database. Share its saved opt-in across
// navigation and story reloads in the same review tab.
const key = "vxpipe.storybook.morseProvider";

export function storyMorseProviderEnabled() {
  return typeof sessionStorage !== "undefined" && sessionStorage.getItem(key) === "true";
}

export function saveStoryMorseProvider(enabled: boolean) {
  sessionStorage.setItem(key, String(enabled));
}

export function storySetupProviders() {
  return setupProviders.filter(provider => provider.id !== "morse_code_api" || storyMorseProviderEnabled());
}

export function storyModelCatalog(catalog: ModelCatalog): ModelCatalog {
  if (storyMorseProviderEnabled()) return catalog;
  return Object.fromEntries(Object.entries(catalog).map(([capability, providers]) => [
    capability, Object.fromEntries(Object.entries(providers).filter(([id]) => id !== "morse_code_api")),
  ]));
}
