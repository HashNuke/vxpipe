import { expect, test } from "vitest";
import { isValidTimezone, tenantNameLength, validateTenantName, validateTimezone } from "./tenantEditValidation";

test("tenant names trim before the minimum length check", () => {
  expect(validateTenantName("  ab  ")).toMatch(/at least 3/i);
  expect(validateTenantName("  Support  ")).toBeUndefined();
  expect(validateTenantName("ab")).toMatch(/at least 3/i);
  expect(validateTenantName("")).toMatch(/at least 3/i);
});

test("timezone accepts UTC, canonical aliases and multi-region names", () => {
  for (const zone of ["UTC", "US/Eastern", "Asia/Calcutta", "America/Argentina/Buenos_Aires", "America/New_York", "Asia/Kolkata"]) {
    expect(isValidTimezone(zone)).toBe(true);
    expect(validateTimezone(zone)).toBeUndefined();
  }
  expect(isValidTimezone("Not/AZone")).toBe(false);
});

test("tenant names count graphemes consistently with the backend", () => {
  expect(validateTenantName("👍👍")).toMatch(/at least 3/i);
  expect(validateTenantName("👍👍👍")).toBeUndefined();
  expect(validateTenantName("  👍👍👍  ")).toBeUndefined();
});

test("tenant names enforce a 256-grapheme upper bound distinct from UTF-16 length", () => {
  expect(validateTenantName("a".repeat(256))).toBeUndefined();
  expect(validateTenantName("a".repeat(257))).toMatch(/256/);
  expect(tenantNameLength("👍".repeat(256))).toBe(256);
  expect(validateTenantName("👍".repeat(256))).toBeUndefined();
  expect(validateTenantName("👍".repeat(257))).toMatch(/256/);
  expect(tenantNameLength("é".repeat(256))).toBe(256);
  expect(validateTenantName("é".repeat(257))).toMatch(/256/);
});
