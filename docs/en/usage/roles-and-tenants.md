---
title: Roles and tenants
description: Set up accounts, tenant permissions and machine access.
sidebar:
  order: 7
---

## First account

For production, set `VXPIPE_SETUP_TOKEN` to a separate random value from
`openssl rand -hex 32`. Select **Continue** after confirming the Installation URL,
then paste it into **Setup token** (**Local setup proof** in 0.8.0). Without this setting
fresh production setup is unavailable. Remove it after account creation.

After migrating an empty installation, open `/auth/setup`. Create the first
Superadmin and save the Installation URL. Keep initial setup reachable only by
the intended operator until this is complete. Subsequent visits use `/auth/login`.
Email identifies an account; Vxpipe does not send verification or password-reset
email.

For a populated installation that has no accounts yet, the trusted source-host
command `mix vxpipe.login` issues a one-time setup proof. Enter it in **Setup token** at `/auth/setup`.
The proof expires after 15 minutes; this command refuses after setup is complete.

## Guided tenant setup

When the installation has no tenants, opening **Tenants** as a Superadmin
takes you to `/getting-started` and creates a **Demo** tenant. An empty
search or an empty list of assigned tenants won’t create a Demo tenant.

After you create a tenant by name, the guide opens for that tenant at
`/t/<tenant-key>/getting-started`. You can connect services, review the MCP
connection instructions, or select **Go to dashboard** and configure services
later. Tenant creators without permission to view services go directly to the
dashboard.

## Roles and tenant assignments

| Role | Access |
| --- | --- |
| Superadmin | All operational resources and all account categories. Retain at least one enabled Superadmin. |
| Admin | All operational resources; can manage ordinary accounts, but not Admins or Superadmins. |
| Tenant Manager template | Read/write operational resources within assigned tenants. |
| Tenant Member template | Read calls and flows within assigned tenants. |

Ordinary roles can be edited. Authorization uses their registered permissions,
not their names. A Read or ReadWrite tenant assignment caps a role's assigned-
tenant grants; it never adds a missing permission. Calls and flows always
belong to a tenant, even when a role can access every tenant.

Use the tenant directory to create tenants, then assign users the access they
need. Platform services are installation resources; tenant membership alone does
not authorize editing them.

### Tenant name and timezone

With a tenant selected, open **Tenant Settings** in the sidebar to change its name or timezone. You can also choose **Edit** beside that tenant in the directory.
Choose **View** to open its workspace. The editor displays its key below the form with a **Copy** button. Saving returns you to the directory and shows a confirmation.
Admin and Superadmin can edit these settings. Custom roles need the installation permission `tenants.write`, which also allows creating tenants and editing settings across the installation. The Tenant Manager and Tenant Member templates do not include it. Names must contain
at least three characters after trimming. The tenant key remains the same when
you rename a tenant.

Search **Timezone** by city, timezone name, or GMT offset. Each option shows its
current offset and lists major cities when available. Choose the region that
matches the tenant so daylight saving changes apply on the correct dates.

Database timestamps use UTC. Tenant pages display each instant in the selected
timezone, and voice agents’ `get_datetime` tool returns the current time in that
zone. The default is UTC. [Call details](call-details.md) shows call times in this zone.

## Passwords and recovery

Passwords accept 15–128 characters, including spaces. Users change their own
email/password at `/account` by confirming their current password. Administrators
can reset accounts only within the role rules above. There is no reset email.

If Superadmin passwords are unavailable, run `mix vxpipe.recover` from the trusted
source host with the installation's database configuration. At `/auth/recover`,
enter the one-time proof, an existing Superadmin email and a new password. The
proof expires after 15 minutes. Recovery re-enables that account and revokes its
old sessions. Treat the printed proof as a secret.

Browser sessions expire after 12 hours. Password, role, membership and status
changes invalidate affected sessions. Logout revokes the stored session.
Revoking account access does not terminate a call already admitted.

## API keys

Manage keys under **Settings → API Keys** (`/api-keys`):

- **Create & Join Calls:** one tenant's `calls` scope.
- **Full Tenant Access:** one tenant's independent `admin` and `calls` scopes.
- **Full Platform Access:** installation authority; issuance is Superadmin-only.

The secret is returned once. Save it in the integrating backend's secret store.
Listings show metadata and a masked suffix, never a recoverable secret. Issue a
replacement, move clients to it, then revoke the old key. Revocation rejects new
authentication; it does not undo existing calls or consume their join credentials.

Key management permissions do not themselves allow issuing more authority than
the actor possesses. Provider credentials are separate: they authorize Vxpipe to
call an external service. API keys authorize an external client to call Vxpipe.

Platform MCP uses browser OAuth consent, not static API keys. See
[Platform MCP](platform-mcp.md).
