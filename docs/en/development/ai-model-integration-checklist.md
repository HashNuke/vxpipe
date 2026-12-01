---
title: AI model integration setup
description: Connection, registration and release checks for AI model providers.
---

One provider connection can serve multiple capabilities. Check the installed
provider manifest and use the checklist for each capability the connection exposes.

- [LLM](llm-integration-checklist.md)
- [Text-to-speech](text-to-speech-integration-checklist.md)
- [Speech-to-text](speech-to-text-integration-checklist.md)
- [Speech-to-speech](speech-model-integration-checklist.md#speech-to-speech)
- [Decisions](decisions-integration-checklist.md)

## Connection and release

- **Qualify each capability.** Record the model and API version, transport,
  region, required scopes, plan access, limits and lifecycle status. Test the
  capability with the account and region you intend to support. A catalog
  or management endpoint verifies only the access it exercises.
- **Register and connect.** Declare installed capabilities in the provider
  manifest and add or update the AI models directory entry. Wire the
  Integrations modal for create, edit, test and remove. Mask secrets and
  surface actionable auth, scope and quota errors. Keep provider credentials
  and endpoint selection server-side.
- **Verify saved bindings.** Exercise authoring, validation, admission and
  runtime with the same named tenant or authorized inherited platform
  connection. Test rotation, removal, permission failures and the
  resulting catalog invalidation. Retain the identity of an admitted call.
- **Record release evidence.** Use encoded protocol fixtures and test a
  saved configuration through its normal runtime. Inspect changed Console
  flows at desktop and mobile widths. Run the owning suites and umbrella
  checks, and use default-excluded hosted cases for account access. Record
  supported capabilities and remaining release gates. [Testing and verification](testing.md)

See [Adding providers and integrations](providers-and-integrations.md) for
ownership, directory validation and publication.

## Shared speech checks

- **Descriptors and catalogs.** Declare validated model and option descriptors
  with one recommended model per capability. Fetch documented catalogs
  with bounded pagination and refresh. Use scoped snapshots for remote
  data and curated entries where needed. Check stale and empty results,
  refresh failure, and isolation by every dimension that affects results.
- **Media and lifecycle.** Verify readiness, native codec, sample rate and
  channels in each direction, and duration-preserving PCM conversion. Bound
  ingress and output credit where applicable. Test idle timeouts, keepalive,
  stalled progress, shutdown, retries and stale events. Record request IDs,
  timing and usage without logging credentials or call content.
- **Acceptance.** Run the common speech conformance and encoded-wire fixtures
  and a saved-room test. Check media formats and pacing on supported carrier
  routes. Run Lean for source-cutover and speech state-machine changes.
  [Speech and media runtime](speech-runtime.md)

## Provider-specific deviations

Record each deviation beside the relevant checklist. State the affected
model and route, the difference in the provider contract, how Vxpipe maps or
limits it, and the fixture or hosted evidence. For a new provider with the
same behavior, reuse the existing semantic contract and adapt the wire
mapping locally. Verify that the new model meets the same acceptance cases.
Update the notes when the provider or adapter changes.
