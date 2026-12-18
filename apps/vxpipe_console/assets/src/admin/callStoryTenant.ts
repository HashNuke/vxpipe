import { tenants as journeyTenants } from "./authentication/fixtures";
import { callFixture } from "./callFixtures";
import type { TenantContext } from "./flowTypes";
import { tenants } from "./tenantFixtures";

const contexts: TenantContext[] = [
  callFixture("populated").tenant,
  callFixture("long-content").tenant,
  ...journeyTenants,
  ...tenants,
];

export function callStoryTenant(key: string): TenantContext {
  return contexts.find(item => item.key === key) ?? { key, name: key };
}
