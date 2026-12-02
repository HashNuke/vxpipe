---
title: LLM integration checklist
description: Model catalog, streaming dialogue, native tools and replay acceptance for an LLM provider.
---

Apply the [shared connection and release checks](ai-model-integration-checklist.md)
for each LLM connection. Exercise the exact native or compatible API route
selected by Agent Runtime.

- **Register the inference route.** Declare the ReqLLM adapter under `:llm`
  and the credential handler in the registered provider manifest. Add the public
  ID to both Call Engine `model_inference` clauses (validation and adapter
  lookup) and to plan startup, which resolves the credential and selected model
  before initializing ReqLLM.
  [Manifest](../../../apps/vxpipe_providers/lib/vxpipe/providers/fireworks.ex),
  [capability catalog](../../../apps/vxpipe_call_engine/lib/vxpipe/call_engine/capability_catalog.ex),
  [startup](../../../apps/vxpipe_call_engine/lib/vxpipe/call_engine/plan_startup/agent_model.ex)
- **Expose the connection in Console.** Include the provider in the setup
  catalog, credential form and service response validator. If onboarding offers
  sample calls, align its eligibility check with the sample provider list and
  model ID.
  [Setup catalog](../../../apps/vxpipe_console/assets/src/admin/setupCatalog.json),
  [response validator](../../../apps/vxpipe_console/assets/src/admin/adminApi.ts),
  [sample eligibility](../../../apps/vxpipe_console/assets/src/App.tsx)
- **Discover runnable models.** Map the public ID to its ReqLLM provider and
  default model. Register the models.dev source for refresh. Exercise both a
  cached provider row and a repository miss, which uses bundled LLMDB records
  and local overrides. Use `ModelOverrides` for missing bundled models or
  execution hints such as wire protocol and token-limit key.
  [Refresh](../../../apps/vxpipe_persistence/lib/vxpipe/persistence/models_dev_worker.ex),
  [model catalog](../../../apps/vxpipe_agent_runtime/lib/vxpipe/agent_runtime/model_catalog.ex),
  [overrides](../../../apps/vxpipe_agent_runtime/lib/vxpipe/agent_runtime/model_overrides.ex)
- **Check the editor listing.** Verify the exact selected ID through startup,
  including any alias or routed model ID. The listing requires text output,
  excludes image and video output, requires tool support and tests translation
  with empty options. Check the advertised context limit when available.
  [Editor catalog](../../../apps/vxpipe_call_engine/lib/vxpipe/call_engine/model_catalog.ex),
  [listing and filters](../../../apps/vxpipe_agent_runtime/lib/vxpipe/agent_runtime/model_catalog.ex)
- **Validate public options.** Allowlist common and provider-specific inputs,
  set auth and transport server-side, and enforce provider routing policy.
  Validate translated chat options with
  `ReqLLM.Provider.Options.process/4` using `on_unsupported: :error`. Google
  accepts at most one of `google_thinking_budget` and `google_thinking_level`.
  DeepSeek maps `thinking` (`enabled` or `disabled`) to a typed object. ZenMux
  accepts `provider.fallback` and `provider.routing` fields `type`,
  `primary_factor` and `providers`.
  [Option translation](../../../apps/vxpipe_agent_runtime/lib/vxpipe/agent_runtime/provider_selection.ex)
- **Check output limits.** DeepSeek, OpenRouter, Fireworks and Mistral default
  `max_tokens` to 4096. OpenAI translates public `max_tokens` and applies
  that default when `extra.constraints.token_limit_key` is `max_output_tokens`
  or `max_completion_tokens`. Verify the encoded cap on a bounded request.
  [Provider defaults](../../../apps/vxpipe_agent_runtime/lib/vxpipe/agent_runtime/provider_selection.ex),
  [request projection](../../../apps/vxpipe_agent_runtime/lib/vxpipe/agent_runtime/provider/req_llm/request_projection.ex)
- **Pin the reply strategy.** For `mode_message_v1`, pin the model and reply
  strategy at configuration. Google uses `google_object` only with JSON
  Schema support and a successful offline schema-plus-tool probe. Otherwise
  it uses `portable_json`, also selected whenever `google_grounding` or
  `google_url_context` is present. Non-Google models use
  `openai_responses` on the Responses surface and `portable_json` otherwise.
  [Configuration](../../../apps/vxpipe_agent_runtime/lib/vxpipe/agent_runtime/provider/req_llm/config.ex),
  [strategy selection and encoding](../../../apps/vxpipe_agent_runtime/lib/vxpipe/agent_runtime/provider/req_llm/reply_strategy.ex)
- **Handle provider wire quirks.** Implement provider-specific encoding or
  decoding in the Agent Runtime adapter, or fix the issue upstream in ReqLLM.
  Add a wire regression test for the affected request or response. ExMCP is
  the only dependency Vxpipe may fork or patch.
- **Settle buffered and streamed replies.** Test encoded ordinary and native
  tool rounds in both speaker and listener modes. Check the strict
  `participant_message` envelope. Speaker requires nonblank text, and
  listener also permits null. Exercise incremental deltas, refusal,
  truncation, cancellation and errors after partial output. Check the
  terminal event and keep raw deltas and private reasoning out of playback
  and public history. At stream completion, distinguish provider-reported
  token counts from estimates. Verify locally measured time to first output
  and total request duration.
  Check the context limit and reported output usage before allowing one
  correction within the remaining token budget and original deadline.
  [Decoder](../../../apps/vxpipe_agent_runtime/lib/vxpipe/agent_runtime/dialogue.ex),
  [terminal wire cases](../../../apps/vxpipe_agent_runtime/test/vxpipe/agent_runtime/provider/universal_terminal_wire_test.exs),
  [repair tests](../../../apps/vxpipe_agent_runtime/test/vxpipe/agent_runtime/dialogue_repair_test.exs)
- **Continue native tools and history.** Keep authorized tools available
  on ordinary, result, asynchronous completion and idle rounds. Exercise
  multiple rounds and multiple calls in one round. Check that fragmented
  arguments assemble correctly and each result carries its call ID. Keep
  opaque replay private, bounded and tied to the provider, model and source
  message. Verify speech settlement. After recovery or compaction, replay
  protected tool and reasoning state on the same permitted upstream. Keep
  opaque data out of summaries.
  [Wire round trip](../../../apps/vxpipe_agent_runtime/test/vxpipe/agent_runtime/provider/mistral_chat_test.exs),
  [tool rounds](../../../apps/vxpipe_agent_runtime/test/vxpipe/agent_runtime/tool_round_test.exs),
  [compaction](../../../apps/vxpipe_agent_runtime/test/vxpipe/agent_runtime/replay_lifecycle_test.exs)
- **Verify the saved workflow.** Save and publish a call spec with the
  provider selected on a participant. Start the room and follow an
  authorized tool call through completion. Extend the installed-provider
  wire matrix, fixed live model selection and tagged conversation harness.
  Register the key name in the live runner and env template.
  Run `bin/livetests run --only <provider-tag>` and record elapsed time and
  usage for each conversation step.
  [Saved-room example](../../../apps/vxpipe_console/test/integration/universal_reply_hangup_test.exs),
  [hosted cases](../../../apps/vxpipe_agent_runtime/test/integration/universal_replies_test.exs),
  [step evidence](../../../apps/vxpipe_agent_runtime/test/support/live_universal_conversation.ex)

## Provider-specific deviations and reusable handling

Use the [LLM reply contract](providers-and-integrations.md#llm-reply-contract)
for every route. Check the encoded continuation before enabling a model
or alias.

| Integration | Difference and Vxpipe handling |
| --- | --- |
| Google AI Studio | GenerateContent replay retains signed parts in their original order and checks the wire model and source text/tool calls before restoring them. [Replay adapter](../../../apps/vxpipe_agent_runtime/lib/vxpipe/agent_runtime/provider/req_llm/google_replay.ex), [signed wire fixtures](../../../apps/vxpipe_agent_runtime/test/vxpipe/agent_runtime/provider/google_replay_wire_test.exs) |
| Mistral | Translation admits only `mistral-small-latest`, `mistral-small-2506` and `mistral-small-2603`. Listing runs that same check on candidate records. Verify speech models under their separate STT and TTS checks. [Allowlist](../../../apps/vxpipe_agent_runtime/lib/vxpipe/agent_runtime/provider_selection.ex), [catalog filter](../../../apps/vxpipe_agent_runtime/lib/vxpipe/agent_runtime/model_catalog.ex) |
| OpenAI Responses | Restore supported reasoning items and the optional assistant phase (`commentary` or `final_answer`). Reject incompatible phases. [Replay adapter](../../../apps/vxpipe_agent_runtime/lib/vxpipe/agent_runtime/provider/req_llm/openai_replay.ex) |
| DeepSeek and Fireworks | `chat_reasoning_v1` restores private thinking text in the local message. On the wire, ReqLLM sends `reasoning_content` to DeepSeek and omits it from Fireworks tool continuations. For a host-settled final reply, retain it only when the settled mode and text match. Fireworks maps models.dev source `fireworks-ai` to public ID `fireworks`, then to ReqLLM's `:fireworks_ai`. Its default ID includes `accounts/fireworks/models/`. [Replay adapter](../../../apps/vxpipe_agent_runtime/lib/vxpipe/agent_runtime/provider/req_llm/chat_reasoning_replay.ex), [settlement](../../../apps/vxpipe_agent_runtime/lib/vxpipe/agent_runtime/pending_reply_replay.ex), [default model](../../../apps/vxpipe_agent_runtime/lib/vxpipe/agent_runtime/model_catalog.ex) |
| OpenRouter and ZenMux | While history contains `router_chat_v1`, validate the provider, model, wire model, source message and generation-options digest. Use the requested model in call metadata and reuse its configured routing options for continuations. Configured router calls stream. The stream decoder uses native tool calls. Explicit buffered calls use ReqLLM’s reasoning-text fallback, which can replace native calls when the reasoning contains matching tool syntax. [Router adapter](../../../apps/vxpipe_agent_runtime/lib/vxpipe/agent_runtime/provider/req_llm/router_replay.ex), [continuation wire tests](../../../apps/vxpipe_agent_runtime/test/vxpipe/agent_runtime/provider/router_replay_wire_test.exs), [native-call wire tests](../../../apps/vxpipe_agent_runtime/test/vxpipe/agent_runtime/provider/router_native_call_test.exs) |
