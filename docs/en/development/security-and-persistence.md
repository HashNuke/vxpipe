---
title: Identity, persistence and security boundaries
description: Authorization, encrypted records, OAuth ownership and safe request boundaries.
sidebar:
  order: 6
---

## Authority and transactions

Identity owns account/role policy; Calls owns tenant resources and call workflows.
Persistence implements their ports, constraints and transaction boundaries.
Authenticate the actor, resolve the real resource tenant, then authorize the
operation. User-supplied IDs and cached browser permission state confer no authority.

Mutations revalidate relevant authority inside the transaction. A role change
checks both the current and requested account category; an Admin cannot demote
another Admin and then manage that account as an ordinary user. The final enabled
Superadmin remains protected. Ordinary role grants come from a fixed permission
catalog; strings, prefixes and wildcard matches cannot invent authority.

Tenant assignments cap assigned-scope grants. Built-in operational access and
privileged account-management permissions remain distinct. API-key issuance must
not delegate more authority than its issuer possesses.

Database transactions never wait for provider network work. Long operations
read validated identity/generation, perform bounded I/O, then conditionally commit
against current authority and the observed generation. Stale results fail closed.

## Credential domains

| Credential | Where it is used |
| --- | --- |
| Browser session | Console login and authorized session-only product operations. |
| Vxpipe API key | External product HTTP operations within its explicit scopes. |
| Participant join token | One scoped call admission. |
| Inbound OAuth grant | External client access to Vxpipe platform MCP. |
| Provider credential | Vxpipe's request to an AI/speech/carrier provider. |
| Outbound MCP grant | One tenant connection's authorization on an external MCP. |

Do not substitute one for another. An Authorization header never falls back to a
browser session. `/mcp` rejects static Vxpipe keys. Browser account revocation does
not retroactively terminate admitted calls or rotate independently issued keys.

Passwords use Argon2. Opaque browser tokens and API keys are stored as digests;
public IDs and masked hints are separate metadata. Setup/recovery proofs are
single-use, expiring secrets. Authentication attempts use database-backed limits;
required-store failures do not grant access. Browser mutations retain CSRF and
origin checks.

## Encryption at rest

Provider secrets, outbound MCP credentials and tenant webhook private keys
use the installation keyring with OTP AES-256-GCM, fresh nonces and
authenticated identity metadata. The envelope is
bound to its purpose, owner, record identity and relevant version/configuration
fields. Copying ciphertext to another tenant or changing authenticated identity
does not create a usable secret.

Each tenant has a generated Ed25519 signing pair. The encrypted envelope
binds the tenant, signing version and ordered public keys. Deliveries use
the active registration
ID to bind a [v2a signature](../usage/integrations.md#verify-a-delivery) to
the intended receiver. Only Vxpipe decrypts the private signing material.
Rotating a tenant signing key allows one overlapping predecessor.
Each signed webhook contains a random response token. Vxpipe stores only
its SHA-256 digest on the data request. Authentication matches the digest
and request ID, checks expiry and requires the active destination revision,
original tenant, call and requesting agent.

Key IDs are immutable. PostgreSQL stores the data keys in one authenticated
envelope bound to installation ID, revision and active key ID. The external
installation key stays outside PostgreSQL. Reads of inventories
use safe metadata without decrypting all rows. Private structs redact inspection,
and sensitive queries disable SQL logging/query telemetry that could contain
parameters or results. Supervisor child arguments also need nonsecret handles:
custom `Inspect` alone cannot sanitize an OTP crash report's raw arguments.

Provider inheritance is by exact provider/name: an existing tenant record wins,
including an invalid/unreadable one. Only absence permits the allowed platform
binding. For outbound MCPs, an active tenant connection takes precedence over a platform
connection with the same normalized endpoint. Database indexes enforce unique
platform endpoints separately from tenant endpoints. Existing tenant ciphertext
keeps its tenant-bound identity. Platform envelopes use a separate authenticated
identity and version.

See [Operations](../usage/operations.md#rotate-data-keys)
for coordinated key rotation across provider records, tenant webhook keys,
MCP grants and pending authorization attempts. Re-encryption must not change the external credential.

## Inbound platform MCP OAuth

Gateway and MCP House own the MCP protocol boundary. Boruta processes OAuth through
Identity/Persistence adapters; Console owns login and consent. The approved
profile uses public-client authorization code, PKCE S256, CIMD, bounded DCR and
rotating refresh credentials. It is not a general OIDC identity-provider product.

Discovery and challenges use the configured Installation URL and resource
audience. Redirects match registered values, allowing native loopback ports to
vary during authorization. Consent delegates the user's
current permissions and tenant scope; every invocation rechecks authorization.
Revocation prevents continued access even through an existing MCP session.
HTTP API keys and participant admission tokens remain separate.

See [Platform MCP client identification](platform-mcp-clients.md) for CIMD
retrieval, metadata caching and the public-client profile.

## Outbound MCP OAuth

Protocol preparation performs fresh protected-resource/issuer discovery and
validates supported endpoints, issuer, resource, client method and S256 before
starting an authorization attempt. Credentialless preflight never registers a
client or obtains tokens. Invalid/mismatched metadata is not equivalent to missing
metadata and cannot trigger a permissive fallback.

CIMD uses the installation's HTTPS client metadata URL and supported public-client
authentication. DCR performs bounded registration when advertised. Own-client
configuration supplies the supported pre-registered identity. Custom machine
grants require advertised client-credentials support and an implemented confidential
client method; listed recipes may impose a narrower authorization-code flow.

Attempts are encrypted, short-lived and bound to user/session, platform or tenant owner, draft,
connection generation, installation revision, issuer, callback and resource.
Issuers advertising RFC 9207 return an exact `iss` on the shared callback. For
other issuers Console registers a distinct callback path derived from the exact
issuer URL. The issuer-specific CIMD document advertises only that redirect.
For a pre-registered client, copy the callback shown for the selected issuer.
Console checks the received path against the saved redirect before redemption
and verifies any supplied `iss` on either route.

State is stored as a digest. Console locates the attempt for the
same browser identity, rechecks authority, claims it once and exchanges the code
without automatic replay. It initializes the MCP and discovers tools before a
conditional save. A failed replacement preserves the working connection.

This durable attempt store supports callbacks on another application instance.
A node-local OAuth listener/transaction registry would not provide that property.
Only nonsecret matching draft context returns to the browser after cancellation
or failure; provider tokens and PKCE material stay server-side.

## Renewal and request credentials

Grant generation/configuration identity is separate from ordinary access-token
revision. Normal renewal must not change selected tool identity. A durable claim
coordinates refresh-token rotation across callers/nodes; commit accepts only the
matching claim and grant revision. An uncertain token exchange retains an ambiguity
fence rather than retrying a potentially consumed token.

Machine grants reacquire access through their configured client method; an
unexpected returned refresh token is not adopted as a delegated grant.
Disconnect/replacement fences old renewal results and erases usable secrets.

Each outbound MCP HTTP operation resolves current headers against the pinned
tenant, connection, generation, endpoint and method. Sessions keep nonsecret
resolver descriptors, not a bootstrap token snapshot in supervisor arguments.
OAuth renewal never opens browser consent from a call request, and a challenge
does not authorize automatic replay of a submitted tool.

## Network and data boundaries

Endpoint validation retains meaningful MCP paths and nonsecret query values.
Recognized credential query names, userinfo and invalid encodings are rejected;
operators still must not hide secrets under arbitrary path/query names.
Discovery, redirect and resource fetching enforce their bounded public-destination
policy. A tenant-supplied URL is not authority to access local infrastructure.

Provider transports keep headers and buffered payloads out of routine status and
telemetry. The owned Mint/WebSocket path avoids dependency telemetry that exposed
connection credentials; filtering one subscriber would leave other subscribers
exposed. Raw protocol evidence is private unless explicitly projected safely.

The Installation URL uses a bounded per-node ETS cache, not request Host headers.
Expired unavailable state is not silently served forever. The editor reads the
authoritative revision; local writes invalidate cached origin state. Explicit
deployment overrides and accepted carrier-leg snapshots retain their own owners.

## Verification

Test denied cross-tenant reads/writes, privilege-category changes, stale generations,
revocation during I/O, authenticated ciphertext binding and actual request-header
selection. Independent-node OAuth tests cover callback/renewal coordination;
they do not prove that live call rooms migrate across nodes. See
[Testing and verification](testing.md) for protocol and application lanes.
