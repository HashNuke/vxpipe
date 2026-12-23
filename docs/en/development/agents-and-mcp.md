---
title: Agent runtime, tools and outbound MCP
description: Shared tool execution, participant-owned sessions and tenant catalog maintenance.
sidebar:
  order: 5
---

## Model and tool responsibilities

`vxpipe_agent_runtime` runs the streamed model/tool loop directly on ReqLLM.
Jido is not part of the current runtime. A Session owns per-activation model
context and repeated rounds; Call Engine owns call policy and tool effects.
The model adapter does not call tenant repositories or acquire room authority.

The activation's `ToolDescriptors` compile selected schemas alongside a private
`ToolRegistry`. Native STS receives only the wire-safe schema projection while
its runtime retains the same executable bindings used by LLM agents.
`InvocationRegistry` admits bounded work; `InvocationExecution` handles platform,
host, variable, transfer and MCP bindings.

Both paths check the exact participant/activation, selected name, arguments,
current permission and resource pins. A platform result can contain a local
effect, such as transfer or hangup, plus a public result; serializing the effect
as ordinary JSON would not perform the action.

## Activation-owned MCP sessions

Each agent has one tool owner. For an LLM agent, that owner is the activation
supervisor. Its optional TTS tree runs separately under the participant
capability supervisor. For a native STS agent, the STS tree itself owns the
tools and MCP sessions. See [speech ownership](speech-runtime.md#ownership-and-startup)
for the lifetime of each tree.

```mermaid
flowchart TD
  Room[Room incarnation] --> Participant[Agent participant]
  Participant --> Activation[LLM activation supervisor]
  Participant --> Speech[Participant capability supervisor]
  Speech --> Voice[Optional TTS tree]
  Speech --> Native[Native STS tree]
  Activation -. LLM .-> Tools[Tools for this activation]
  Native -. STS .-> Tools
  Tools --> Invocations[Invocation registry and workers]
  Tools --> Owner[Integration owner]
  Tools --> Sessions[MCP session supervisor]
  Sessions --> Client[MCP House client and transport]
  Owner -. bindings .-> Client
```

The owner identity is a fresh local PID/reference, separate from saved connection
identity and credential authority. Tenant A's saved connection can be used by
call 1 through owner P1 and call 2 through P2. Restarting call 1 creates P3; a late
close/result for P1 cannot resolve to P3.

Only integrations selected by that activation are opened. Compatible aliases may
share a session within one activation, after endpoint, configuration, credential
pins and effective transport policy agree. Other calls/activations have separate
sessions. Catalog/tool pins and alias execution limits remain independent.

The owned tree includes asynchronous POST work, stream readers, reconnect/health
work and relevant credential-operation observers. Vxpipe supplies the caller's
ownership and authorization policy.
MCP House provides the session transport, per-phase deadlines and credential
callbacks. The Gateway's `Vxpipe.Gateway.MCP.Handler` implements
`McpHouse.Server.tools/1` from the platform operation catalog when the endpoint initializes.
The Gateway checks the current actor, origin, and session on each request before
dispatching through that module. Both the Gateway and outbound client depend on the
same Hex release, pinned in the umbrella’s `mix.lock`. [MCP House 0.6.0](https://hex.pm/packages/mcp_house/0.6.0)

Root registries and credential coordination remain shared. They do not pool live
call sessions. Bounded connection checks, OAuth operations and background catalog
refresh use explicit temporary operation owners outside calls.

## Saved headers during the transport upgrade

Run `mix vxpipe.mcp_credential.check_headers` from an operator session configured
for the installation's database and credential keyring. It reads connected MCP
records in batches and prints one JSON finding per affected connection followed
by the number checked. Each finding identifies the connection by public ID.
A reserved field needs removal or replacement. For leading or trailing spaces
and tabs, check the value expected by the peer before updating the connection.
An unreadable record requires a keyring check and a repeat scan. The inventory
leaves credential values in place and omits them from its output.

## Startup, retirement and failure

Vxpipe resolves saved OAuth headers at each session handshake and refreshes tokens
with five minutes or less remaining. POSTs and stream GETs reuse that session's
headers. Before submitting a request for a saved connection, Vxpipe checks that
the consuming tenant can still use that connection ID and generation. A tenant
override or a Vxpipe disconnect therefore takes effect on an open session.
The upstream server can still reject the cached token if it expires or the
upstream account revokes it. If the server expires the session with HTTP 404, the replacement
handshake resolves the credentials again. Cleanup checks the current grant
without refreshing it.

Initialization and current credential checks complete before bindings become
ready. Failure opening a later integration must close every partially opened
child and lease. Network work stays off RoomAuthority and shared supervisor
startup callbacks.

Retirement closes admission first, rejects later submissions, then drains or
cancels owned work and transports. Transfer, disconnect, startup failure, owner
death and call shutdown all preserve this boundary. Process ancestry and monitors
enforce abrupt cleanup; best-effort session DELETE is not the correctness proof.

Client loss invalidates bound handles. Recovery uses the existing bounded
activation restart policy and a fresh owner, with revalidation. Never leave a
binding pointing at a replacement client or automatically replay a submitted
tool request. One activation's loss does not retire another call's session.

Local cancellation cannot undo an external mutation. Distinguish known rejection
before submission from an unknown result after submission. Retirement prevents
new submissions on the retired session. For credentials resolved on each request,
revocation prevents the next submission. An already accepted operation can still
finish.

## Completion and conversation behavior

Blocking and non-blocking tools share admission, result validation, deadlines,
history visibility and usage. A hold does not enqueue a new caller turn.
When one host or remote MCP lookup is blocking, an LLM desk without
guardrails can answer once after asking the caller to wait. Vxpipe checks
that the connection still owns the request and that the caller transcript
is still readable. The model receives the interruption as temporary context
for that reply, with tools disabled. The model decides whether to answer
a clarification or stay silent after a stop or topic change. The interruption
does not enter model history. A detached caller cannot restart a reply.
Guarded desks keep the result for the next authorized input.

Non-blocking results retain their invocation association while the
conversation proceeds.

Native completion crosses the semantic speech API with the correct response
context. A reversible output hold must not lose the completion lease. Release
requires evidence that the consumer accepted the result, not merely that a worker
sent it. Transfer/hangup may legitimately retire the source before a reply.

Duplicate protection is bounded to admitted/retained invocation identities.
Fresh references rejected before registry admission and evicted IDs are outside
that guarantee. Retention is not an exactly-once protocol for an arbitrary server.
Provider-specific encoding belongs in adapters; no provider implements a separate
executor or MCP authorization path.

## Tenant catalog cache

`SavedMCPCatalog` exposes cached tool metadata without decrypting credentials or
contacting servers. Compilation pins connection/configuration/catalog identity;
unsupported schemas are omitted from selection and rejected when selected
explicitly. Native-only flows do not require MCP storage.

Static save discovers the initial catalog. OAuth completion discovers it after
authorization/token exchange, including CIMD/DCR. Each tenant or platform connection owns a catalog because its upstream
account determines which tools it can see. Tenants inheriting a platform
connection share that catalog and retain independent live sessions. A cache hit removes
per-call catalog discovery, not per-activation initialization or current request
authorization.

Oban lives in Persistence and invokes Calls' queue-independent maintenance ports.
The minute sweep selects bounded indexed batches; refresh workers resolve current
credentials and use temporary owned sessions. No database lock is held during
network discovery. Default expiry is one hour, with a 30-minute scheduling window,
batch size 100 and four catalog jobs per node.

Eligibility is:

```text
connected
and (refreshed_at missing or older than configured expiry)
and (refresh_scheduled_at missing or at least 30 minutes old)
```

Under a short row lock, recheck eligibility and insert the job plus timestamp in
one transaction. Matching queued/running/retryable work suppresses another job
even after 30 minutes. Oban uniqueness is a secondary guard; a uniqueness conflict
does not advance the timestamp. Retries, orphan recovery and pruning use Oban's
existing mechanisms.

Job arguments contain IDs, generation and scheduling timestamp, never secrets.
Execution rechecks status, pins and freshness. Complete discovery is published
only if those values and the previously observed `refreshed_at` still match.
Accepted publication advances freshness monotonically, even for an empty or
unchanged catalog. Failures retain the prior complete snapshot. A late job cannot
replace a newer manual refresh or revive a disconnected connection.

## Model context and compaction

Transient variable projections respect the active participant's permissions.
Pending invocation snapshots remain host-only control state for admission and
compaction protection; they are excluded from model text, provider payloads and
token estimates. Original native tool calls, running submission acknowledgments
and later engine completion observations remain append-only conversation history.
Compaction uses the pinned model, credential and accepted native
routing options; it does not choose a new recipient. Its bounded summary request
has no tools, variable projection or executor authority.

Accepted summaries remain untrusted assistant-role derived data inside the
Session. They never replace persisted transcripts or become system instructions.
Protected recent/context entries remain intact. Conservative byte-based budgeting
is not an exact provider tokenizer; unknown limits and oversized/invalid summaries
fail without recursively deleting protected content. Usage records the real
summary attempt separately. Automatic compaction is disabled by default.

## Tradeoffs and verification

A global connection pool would reduce handshakes but break call-owned lifetime
and isolate failures poorly. Per-activation sessions increase socket/initialization
cost in proportion to active selected integrations; cached catalogs, shared grant
coordination and bounded concurrency limit avoidable work. Synthetic load results
are not a hosted capacity guarantee.

Run [`bin/test-shared-tools`](../../../bin/test-shared-tools), focused ownership
and catalog-worker tests, and the [MCP protocol lanes](testing.md#mcp-protocols).
Verify actual worker/socket drainage, stale handles, partial startup, current
credentials and cross-tenant isolation rather than checking only parent PIDs.
