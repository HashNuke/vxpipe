import type { Decorator } from "@storybook/react-vite";
import { VoiceCatalogContext } from "../voiceCatalog";
import { storyVoiceCatalog } from "../voiceCatalogFixtures";

export const withStoryVoiceCatalog: Decorator = Story => (
  <VoiceCatalogContext value={storyVoiceCatalog}><Story /></VoiceCatalogContext>
);
