---
title: LLM integration checklist
description: Model catalog, streaming dialogue, native tools and replay acceptance for an LLM provider.
---

Apply the [shared connection and release checks](ai-model-integration-checklist.md)
for each LLM connection. Exercise the exact native or compatible API route
selected by Agent Runtime.

- **Discover runnable models.** Wire the provider into the ReqLLM model
  catalog and use shared refresh, cache and snapshot fallback. Verify
  advertised text output, native tools, context limits and supported
  options on the selected route. Check that the editor and runtime resolve
  the same model, including versioned IDs, aliases and routed upstream IDs.
- **Pin the request contract.** Validate public generation and routing
  options, including reasoning controls and output limits. Keep auth,
  transport settings and upstream selection under provider policy. Pin model
  and replay strategy for the activation. Exercise recovery and compaction
  on the same permitted upstream.
- **Settle streamed replies.** Test real encoded ordinary and tool rounds
  in speaker and listener modes against the shared strict dialogue decoder.
  Verify incremental deltas, structured replies alongside native tools,
  refusal, truncation, errors after partial output, cancellation and terminal
  events. Keep raw JSON and private reasoning out of playback and public
  history. Preserve usage and latency provenance through stream completion.
- **Continue native tools and history.** Exercise actual authorized tools,
  streamed argument assembly, call/result IDs, multiple rounds and
  asynchronous results. Keep opaque provider continuation metadata private,
  bounded and tied to the exact provider, model and source message. Test
  replay and compaction with native tool and reasoning state.
- **Verify the saved workflow.** Extend installed-provider coverage and
  test the encoded provider request, streamed reply and tool round trip
  from a saved participant. Confirm limits, usage and midstream failure in
  fixtures and use the tagged hosted lane for actual provider access.
  [LLM reply contract](providers-and-integrations.md#llm-reply-contract)

## Provider-specific deviations and reusable handling

When a provider needs opaque continuation data, keep it in private replay
and reuse the shared reply and tool contracts. Qualify replay against the
exact route before enabling a model or alias.

| Integration | Difference and Vxpipe handling |
| --- | --- |
| Google AI Studio | GenerateContent continuations may require opaque signatures and original part ordering. The adapter retains them in bounded, private replay tied to the exact model and originating message. [Google replay adapter](../../../apps/vxpipe_agent_runtime/lib/vxpipe/agent_runtime/provider/req_llm/google_replay.ex), [wire fixtures](../../../apps/vxpipe_agent_runtime/test/vxpipe/agent_runtime/provider/google_replay_wire_test.exs) |
| Mistral | The catalog preserves the `mistral-small-latest` alias and exposes text models that can run with tools on the implemented route. Speech models follow their own descriptors and acceptance. [LLM model catalog](../../../apps/vxpipe_agent_runtime/lib/vxpipe/agent_runtime/model_catalog.ex) |
| Routed LLMs | A router may expose upstream-specific reasoning and replay. Bind continuation metadata to the selected upstream, including across retries and compaction. [LLM reply contract](providers-and-integrations.md#llm-reply-contract) |
