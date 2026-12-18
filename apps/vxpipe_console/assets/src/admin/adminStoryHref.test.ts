import { expect, test } from "vitest";
import { adminStoryHref } from "./adminStoryHref";

test("the integration link opens the tenant inventory with its scope and theme", () => {
  const path = "/admin/tenants/library/services";
  const link = new URL(adminStoryHref(path, "dark"), location.href);
  expect(link.searchParams.get("id")).toBe("vxpipe-console-integrations-tenant-inventory--populated");
  expect(link.searchParams.get("args")).toBe("theme:dark");
  expect(link.hash).toBe("#" + path);
});
