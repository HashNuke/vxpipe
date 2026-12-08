import { expect, test } from "vitest";
import { connectionMetadata } from "./connectionMetadata";

test("preserves long self-hosted MorseCode origins in connection settings", () => {
  const origin = "https://" + ["a".repeat(60), "b".repeat(60), "example.test"].join(".");
  const settings = { base_url: origin };
  expect(connectionMetadata({ settings }, () => new Error("Invalid metadata")).settings).toEqual(settings);
});
