# ReqLLM provider wire patch

`provider-wire.patch` adapts the Hex release of ReqLLM 1.31.0 to Vxpipe's
agent-session contracts. `bin/patch-req-llm` verifies the version, patch hash,
and original or already patched source hashes. Setup, CI, and
[QA release preparation](../../scripts/qa/README.md) apply it before compiling
ReqLLM.

ReqLLM 1.31.0 attaches buffered Google function-call signatures upstream.
It also preserves signed text parts and stores native tool history in its
own context. Vxpipe reconstructs provider history from its own session messages
and retains the wire behavior below.

| Provider | Behavior | Automated coverage |
| --- | --- | --- |
| Google | Send raw JSON to the runtime validator. The Vxpipe adapter filters the SDK-generated `structured_output` stream chunk before response assembly and preserves native calls. | `google_dialogue_wire_test.exs` |
| Google | Capture ordered parts and native function call IDs for Vxpipe replay, including signed public and empty parts. Reconstruct the original part sequence and correlate native call/result IDs. | `dialogue_repair_wire_test.exs`, `google_replay_wire_test.exs`, `google_replay_bounds_test.exs` |
| Google | Retain whether output counts were explicitly reported. Use the final streamed usage snapshot and check for decreasing components before allowing bounded dialogue correction. | `google_usage_repair_test.exs` |
| Fireworks | Keep `reasoning_content` in outgoing assistant history when continuing after a tool call. | `chat_reasoning_replay_test.exs` |
| OpenRouter and ZenMux | Preserve opaque reasoning maps, validate their shape, and retain the actual response model for replay. The SDK-only `vxpipe_native_tool_calls_only` option prevents private reasoning syntax from inventing or overwriting native tool calls. | `router_replay_wire_test.exs`, `router_native_call_test.exs` |
| Shared Chat Completions | Retain reported-usage facts for buffered replies and native refusal fields in both buffered and streamed replies. The Session uses these facts to bound corrections and reject refused dialogue or tools. | `chat_usage_repair_test.exs`, `chat_refusal_wire_test.exs` |

The ExUnit tests live under
`apps/vxpipe_agent_runtime/test/vxpipe/agent_runtime/provider/`.
`test/shell/req_llm_patch_test.py` checks installation on pristine sources,
repeat application, and preservation of unknown local edits.

Inworld and Sarvam are speech integrations. Their former chat stream
compatibility patch and the upgrade diffs for ReqLLM 1.29.0 were retired with
the 1.31.0 baseline. On future upgrades, use the wire tests to identify which
behaviors are covered by pristine upstream sources before rebasing the patch.
