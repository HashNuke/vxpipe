import { readFileSync, readdirSync } from "node:fs";
import { join } from "node:path";
import ts from "typescript";
import { expect, test } from "vitest";

const storyFolder = /(^|\/)(stories|sipStories|mcpStories)\//;
// Existing story-only journey helpers awaiting catalogue adoption.
const previews = new Set([
  "admin/ApiKeysSetupPage.tsx",
  "admin/navigation/NavigationEditor.tsx",
  "admin/navigation/NavigationJourney.tsx",
  "admin/navigation/NavigationServices.tsx",
  "admin/navigation/OnboardingPreview.tsx",
]);

test("production modules never import from story folders", () => {
  const violations: string[] = [];
  for (const file of readdirSync("src", { recursive: true, encoding: "utf8" })) {
    if (!/\.tsx?$/.test(file) || storyFolder.test(file) || previews.has(file) ||
        /(?:\.test\.tsx?|\.stories\.tsx|Story\.tsx|Story[^/]*\.ts|Fixture[^/]*\.tsx)$/.test(file)) continue;

    const source = readFileSync(join("src", file), "utf8");
    for (const { fileName } of ts.preProcessFile(source, true, true).importedFiles) {
      if (storyFolder.test(fileName)) violations.push(`${file} → ${fileName}`);
    }
  }
  expect(violations).toEqual([]);
});
