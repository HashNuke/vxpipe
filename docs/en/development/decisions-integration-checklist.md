---
title: Decisions integration checklist
description: Connect a guardrail classifier, verify its scores and exercise it on a saved call.
---

Apply the [shared connection and release checks](ai-model-integration-checklist.md)
to the Decisions endpoint and model you intend to support.

- **Register the connection and adapter.** Add a new provider ID to the
  registry and declare `credential`, `credential_validation` and `decisions`
  in its manifest. Add the ID to Console’s service types, API decoder and
  API-key form. The OpenAI, Google and Jev connection tests send a GET to the
  provider’s model list. Verify account access to the selected classifier
  with a Decisions request.
  [Registry](../../../apps/vxpipe_providers/lib/vxpipe/providers/registry.ex),
  [Jev manifest](../../../apps/vxpipe_providers/lib/vxpipe/providers/jev.ex),
  [credential form](../../../apps/vxpipe_console/assets/src/admin/ServiceCredentialForm.tsx)

- **List and bind the model.** Return model IDs as strings from `models/0`.
  The catalog sorts them and marks the first as default. The Console picker
  fetches models for providers with an available credential. To bind a
  provider adapter, select a listed model, leave both `options` and
  `provider_options` empty, set `languages` to `[]` and `vad` to `false`.
  Implement `new/1` for the selected model and privately resolved API key.
  Pass the bound configuration, evidence, questions and runtime options to
  `evaluate/4`.
  [Model catalog](../../../apps/vxpipe_call_engine/lib/vxpipe/call_engine/model_catalog.ex),
  [selection checks](../../../apps/vxpipe_call_engine/lib/vxpipe/call_engine/capability_catalog.ex),
  [binding and evaluation](../../../apps/vxpipe_call_engine/lib/vxpipe/call_engine/decisions.ex)

- **Bound the request.** Use the runtime’s evidence packet. Project each
  policy question to its ID and question text, preserving IDs through
  decoding. The shared builder accepts 1–32 ordered questions with unique
  IDs matching `\A[a-z][a-z0-9_]{0,63}\z` and 1–1,024 bytes of valid UTF-8
  per question. The complete encoded JSON body must fit in 48 KiB. Authored
  policies also cap question text at 16 KiB per event list and require
  unique IDs across all of a participant’s lists.
  [Evidence packet](../../../apps/vxpipe_call_engine/lib/vxpipe/call_engine/guardrails/evidence.ex),
  [request builder](../../../apps/vxpipe_call_engine/lib/vxpipe/providers/decisions_request.ex),
  [policy limits](../../../apps/vxpipe_call_engine/lib/vxpipe/call_engine/call_spec/guardrails.ex)

- **Test scores and refusals.** Require exactly one numeric probability of
  Yes in `[0, 1]` per requested ID. Test missing, extra and duplicate IDs,
  wrong answer counts, malformed scores and provider refusals. An invalid
  result or recognized refusal denies admission with an evaluation error
  and no repair feedback. History can retain valid scores and mark unscored
  questions `:unavailable`. Only a complete evaluation with a required-answer
  mismatch produces a block with feedback.
  [Response decoders](../../../apps/vxpipe_call_engine/lib/vxpipe/providers/decisions_response.ex),
  [duplicate JSON keys](../../../apps/vxpipe_call_engine/lib/vxpipe/providers/decisions_transport.ex),
  [verdict and history](../../../apps/vxpipe_call_engine/lib/vxpipe/call_engine/guardrails/participant.ex)

- **Honor the turn deadline.** Forward the absolute monotonic deadline in
  milliseconds and the `:on_attempt` callback. The standalone transport
  defaults to two seconds. In a call, the earlier of the caller’s deadline
  and the configured evaluation limit (default two seconds) applies. Disable
  Req retries and redirects. The shared transport retries HTTP 429 or 503 at
  most once, only if the delay is shorter than the remaining time. It checks
  cancellation and deadline again before the retry and uses the remaining
  time for connect and receive timeouts.
  [Runtime settings](../../../config/runtime.exs),
  [guardrail startup](../../../apps/vxpipe_call_engine/lib/vxpipe/call_engine/plan_startup/guardrails.ex),
  [transport](../../../apps/vxpipe_call_engine/lib/vxpipe/providers/decisions_transport.ex)

- **Verify attempt accounting.** Check started and finished events for each
  HTTP attempt, including retries. Verify timing, outcome, reported model,
  request ID and reported token counts. Each submitted attempt contributes
  one request to Decisions usage. Missing token counts stay unknown. Check
  private evaluation, question and attempt history on SQL replay. Keep
  credentials and evidence out of logs and question content out of usage.
  [Usage emission](../../../apps/vxpipe_call_engine/lib/vxpipe/call_engine/guardrails/emission.ex),
  [archive recorder](../../../apps/vxpipe_call_engine/lib/vxpipe/call_engine/room_authority/decisions_publication.ex),
  [SQL replay test](../../../apps/vxpipe_persistence/test/vxpipe/persistence/call_details_source_test.exs)

- **Exercise policy in a saved call.** Select Decisions under **Call settings
  → Models**. Verify that guardrail questions require a call-wide selection
  to save and publish, and that the published call uses the pinned
  connection. Test below, at and above both the default threshold (0.70) and
  a custom one. Required Yes passes at or above the threshold. Required No
  passes below it. Cover `before_turn` and speech-bearing `after_turn` for
  LLM + TTS, and `before_outgoing_transfer` for both conversational and
  native speech agents. Empty event lists send zero requests. With outgoing
  transfer questions, reject multiple proposed transfers before checking the
  response. Verify invalid tool arguments also fail before Decisions runs.
  [Editor validation](../../../apps/vxpipe_console/assets/src/admin/callSpecEditor/validationPolicies.ts),
  [transfer checks](../../../apps/vxpipe_call_engine/lib/vxpipe/call_engine/guardrails/transfer_admission.ex),
  [stored connection test](../../../apps/vxpipe_console/test/integration/stored_decisions_connections_test.exs)

- **Run local and hosted acceptance.** From `apps/vxpipe_call_engine`, run
  `mix test test/integration/guardrail_decisions_hosted_test.exs` for local
  HTTP fixtures. From the repository root, run
  `bin/livetests decisions PROVIDER TENANT_ID CONNECTION_NAME` with an
  authorized saved connection. The runner selects one fixed model for each
  of `openai`, `google` and `jev`. Extend the fixtures and hosted selection
  for a new model, and the CLI allowlist for a new provider. Review sample
  count and p50/p95 gate latency by event. For each sample, check the
  reported model and per-attempt usage.
  [Local fixtures](../../../apps/vxpipe_call_engine/test/integration/guardrail_decisions_hosted_test.exs),
  [CLI](../../../bin/livetests),
  [hosted selection and report](../../../scripts/qa/guardrail_decisions.exs)

## Provider-specific deviations and reusable handling

| Integration | Difference and Vxpipe handling |
| --- | --- |
| OpenAI | `gpt-6-luna` posts text input and a predicate list to `/v1/decisions`. Match answers by `name` and read `probability`. A refusal entry yields `:refused` for the batch when the answer names and count match the request exactly. [Adapter](../../../apps/vxpipe_call_engine/lib/vxpipe/providers/openai/decisions.ex) |
| Google AI Studio | Select `gemini-decision-1` and send `models/gemini-decision-1` to `/v1beta/decisions`. Read the `noul` score from each ID-keyed answer. A nonblank `prompt_feedback.block_reason` yields `:refused` unless its trimmed value is `BLOCK_REASON_UNSPECIFIED`, `UNSPECIFIED` or `UNKNOWN`. [Adapter](../../../apps/vxpipe_call_engine/lib/vxpipe/providers/google/decisions.ex) |
| TypeSafe (Jev) | `jev-1.14.0` and `jev-latest` post structured evidence as `state` with ID-keyed `noul` questions to `/v1/systemone`. Reuse the same `noul` answer decoder as Google. HTTP 529 also qualifies for the single retry. [Adapter](../../../apps/vxpipe_call_engine/lib/vxpipe/providers/jev/decisions.ex) |
