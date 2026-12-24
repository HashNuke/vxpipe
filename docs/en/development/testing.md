---
title: Testing and verification
description: Focused tests, browser checks, live providers, MCP conformance and Lynx laws.
sidebar:
  order: 9
---

Test project-owned behavior at the application that owns it. For runtime changes,
write the smallest externally observable failing case, implement the change,
then refactor while it remains green. Do not test guarantees already supplied by
Elixir, OTP or a dependency. Documentation/mechanical changes use proportionate
content, link and build checks.

## Local checks

Run focused tests from the owning child while iterating. For code/dependency
changes, finish from the umbrella root with:

```shell
mix format --check-formatted
mix compile --warnings-as-errors
mix credo --strict
mix test
mix deps.unlock --check-unused
```

For a parallel run of the full offline ExUnit suite after setup, use
`bin/test-parallel` from the umbrella root. It compiles in the test environment
and runs up to three BEAM processes at once. Use `bin/test-parallel --jobs 2`
on machines with less CPU or memory. Keep using `mix test` for focused runs,
the standard failure manifest and single-process troubleshooting.

The runner uses Mix partitions for Call Engine and runs the WebRTC handoff
file separately from the other Gateway tests. All other applications run
together with the umbrella database setup. Each group has a private temporary
directory and failure manifest. The command reports failed groups and exits
unsuccessfully if any group fails. To repeat one group after compilation,
run `MIX_ENV=test mix compile` and then, for example,
`bin/test-parallel --group transfer`.

CI runs those same groups on separate runners. Compilation, formatting,
static checks, the native thread contract, Console asset builds and Console
tests must also pass before the combined check succeeds.

For Console assets, use the existing `mix assets.build` and `mix assets.test`
tasks. Browser workspaces have `npm test`, `npm run check` and
`npm run build-storybook` at the root. Run `mix help TASK` before unfamiliar Mix
tasks/options. Setup and each child test helper define isolated database defaults
and the excluded integration/live lanes.

Use `start_supervised!`, monitors, acknowledgements and explicit failure barriers
to synchronize process tests. Avoid sleeps and liveness polling. Verify exact
ownership, stale completion rejection and resource drainage at the boundary;
do not inspect another application's private state as its public contract.

Keep parameterized tests small: generate a named test that passes its scenario
parameters to a shared function, rather than expanding a large body for every
combination. The WebRTC handoff cases previously drove the compiler alone to
roughly 1 GiB of heap while optimizing duplicated scenarios. Reducing test
concurrency does not remove that single-process compilation cost.

Test helpers that start calls under the application supervisor must register
cleanup for the exact room incarnation. A test process exiting does not stop
application-owned room trees. On a host also serving the app, run builds and
focused tests sequentially; the app container's memory limit does not constrain
host `mix` processes.

## Measuring test time and overlap

After setup, run the two commands separately from the umbrella root. Each writes
to a **new** directory. Keep local reports outside the checkout. The commands
use the offline test configuration and require no provider credentials.

```shell
bin/profile-tests "$HOME/.cache/vxpipe-timing-1" 12501
bin/test-overlap "$HOME/.cache/vxpipe-overlap-1"
python3 -B -m unittest discover -s test/shell -p suite_profile_test.py
```

The optional integer sets the ExUnit seed. `bin/profile-tests` keeps the standard
formatter, concurrency and exit status, and rejects incomplete results even if
Mix exits successfully. In `events.jsonl`, a start record identifies the app,
seed, maximum cases and exclusions. Each test includes its module, expanded
name, child-relative path, line, async flag, outcome and microseconds. The
finish record includes ExUnit phase durations in microseconds. `run.json`
records the Git revision, dirty flag, wall seconds and command status. Compare
like-for-like runs on the same host with warm builds and matching seeds.
Summed case times can overlap and omit cleanup. Use elapsed wall time to
evaluate a scheduling change.

`bin/test-overlap` parses test declarations under `apps/*/test`, including
excluded files, then runs the outgoing-leg and idle-room suites twice each in
separate test VMs, with one active case at a time. It requires OTP native line
coverage. It compiles each selected test file in memory with a setup hook.
The hook resets counters before setup and reads them after fixture cleanup.
Keep pilot files limited to offline cases with a single unconditional setup.
A failed or incomplete run produces no final report.

Inspect `report.json` alongside the source and per-run JSON lines. Static
groups compare assertion syntax and test bodies. Generated cases share source
but have separate expanded names. The report lists each instrumented module,
unmeasured test files, checks it cannot see directly, and empty or varying
coverage. In `review`, the first test's observed lines are contained in the
second's and its direct assertions appear in order, including repetitions.
Pairs are ranked by the first test's mean instrumented duration. This is a
review aid. Line sets omit branch outcomes, order and values. Compare fixture
setup, parameters, tags, helper assertions, process ownership and effects.
Check representative faults against both tests independently before proposing
a consolidation. Reports can include test names and source expressions.
Keep them private.

## Browser and native media

Every UI change needs rendered inspection. Run `agent-browser` with Chrome for
layout, CSS, responsive behavior, accessibility or media APIs. Check desktop and
mobile, important failure/empty/loading states, direct URLs and browser history.
Storybook supports bounded state review; it cannot prove real OAuth, microphone
capture, provider calls or persistence.

Native WebRTC tests use actual local ExWebRTC peers without a browser:

```shell
cd apps/vxpipe_gateway
mix test test/vxpipe/gateway/http/human_transfer_webrtc_test.exs
```

These exercise signaling, decoded audio, private briefing, readiness/cue ordering,
failure recovery and participant teardown. They complement browser interoperability
and live carrier checks. Keep public-network fixtures tagged `integration` and
excluded from the ordinary suite.

## Live providers

Use [`bin/livetests`](../../../bin/livetests), which loads the protected operator
credential file only into its child test process. Do not read, print or modify
that file during routine development. The operator manages credentials from the
checked-in [example](../../../config/live_providers.env.example).

Select only the required provider/app:

```shell
bin/livetests run --only live_deepgram apps/vxpipe_gateway/test/integration
bin/livetests run --only live_elevenlabs \
  apps/vxpipe_console/test/integration/elevenlabs_configured_room_test.exs
```

To run one provider across all owning applications, choose its command below.

```shell
bin/livetests run --only live_cartesia
bin/livetests run --only live_soniox
bin/livetests run --only live_inworld
bin/livetests run --only live_sarvam
bin/livetests run --only live_assemblyai
bin/livetests run --only live_mistral
bin/livetests run --only live_minimax
bin/livetests run --only live_fish_audio
```

With no selection, `bin/livetests run` first makes a billable encrypted SIP test call when
Telnyx is configured. It then runs the tests tagged `live_providers`. These modules carry `live_providers`
and provider tags; they do not use the ordinary integration tag. A broad
`--include integration` must not unexpectedly contact paid providers.

Hosted Guardrails checks use the named connection saved in **Integrations** for OpenAI, Google AI (Gemini), or TypeSafe (Jev). Select an existing QA tenant and a connection that tenant may use. The command loads the installation database and keyring configuration from the checkout, pins the connection identity and owner and starts an isolated call engine. Synthetic caller input, scripted model replies and local speech exercise eleven checks across two compiled calls. Only Decisions requests reach the selected provider.

```shell
bin/livetests decisions openai TENANT_ID CONNECTION_NAME
bin/livetests decisions google TENANT_ID CONNECTION_NAME
bin/livetests decisions jev TENANT_ID CONNECTION_NAME
```

Run the same scenarios against local HTTP fixtures with `mix test test/integration/guardrail_decisions_hosted_test.exs` from `apps/vxpipe_call_engine`.

The hosted report groups gate latency by event and includes sample count, p50, p95, reported model and per-attempt token data. The scripted repair and its time to first local audio are reported separately from Decisions latency.

Distinguish three kinds of evidence:

| Lane | What it proves |
| --- | --- |
| Local contract | Synthetic encrypted records, scoped selection, current authority and deterministic protocol/lifecycle decisions. |
| Live protocol | A real provider accepts the adapter's requests and returns expected evidence. |
| Live configured service | A flow reaches the real provider through normal saved credential/service resolution. |

A direct protocol test with an injected key does not prove tenant resolution.
Generated speech samples may be cached for reuse; review them before committing.

## Live telephony

The harness calls machine-owned test numbers between Vxpipe rooms, not people.
Telnyx carries tests unrelated to Twilio; Twilio-specific lanes require its own
configuration. Public callbacks and WSS are required independently of local
Console/Tailscale access.

```shell
bin/livetests tools:status
bin/livetests telephony:status
bin/livetests run --only live_telnyx
```

With `TELNYX_API_KEY` configured, the default run makes a **billable SIP
test call** before the webhook tests. Run only this check with
`bin/livetests run --only live_sip`. The runner creates a machine-specific
credential connection with SRTP required and retrieves the login through
the Telnyx API on each run. No separate SIP password setting is needed.

The default SIP credential connection requests only PCMU (`G711U`).
Set `VXPIPE_SIP_TEST_CODEC=g722` to select a separate tagged connection
with the suffix `-g722`. The runner requires the inbound codec list to
read back as `G722` followed by `G711U` before moving a number. It refuses
mismatched connections. Clear the variable to return to the PCMU control.
The list permits fallback. Check both dialogs and media before counting
a carrier call as wideband.

Set `VXPIPE_SIP_TEST_REGION=us` or `eu` (default) and
`VXPIPE_SIP_TEST_REGISTRAR=primary` (default) or `secondary`.
Use `bin/livetests run --only live_sip_failover` to simulate a refused
first connection locally and register on the real regional secondary.
`live_sip_tls_compatibility` permits TLS 1.2 alongside 1.3.
`live_sip_udp` checks the default refusal and explicit MD5 exception with
a disposable, numberless credential. UDP exposes signaling and Digest
responses. This diagnostic never changes the Gateway's TLS policy.

For a split test pair, first check `bin/livetests telnyx:inventory`.
Set `VXPIPE_SIP_TEST_CALLER_CONNECTION` to the tagged caller's connection
name. The caller stays there. The tagged QA receiver temporarily loses
its usual inbound route during the test. After an interrupted check use
`bin/livetests telnyx:sip:restore` and verify the inventory again.

Use `bin/livetests run --only live_sip_registration` to check registration,
renewal, listener setup and removal over verified TLS without routing a
number or placing a call. This preflight requests an immediate refresh.
For a real automatic refresh run `bin/livetests run --only live_sip_intervals`.
It waits for 90% of the granted lifetime, about nine minutes for a ten-minute
grant, with TLS keepalives every three minutes. It prints only the grant
duration from the registration response and removes the binding on exit.
This optional check does not move a number or place a call.

The full check requires the short preflight to pass
before moving the tagged receiver to SIP. It makes a loopback carrier
call, checks the calling number and exchanges distinct tones through both audio
pipelines. It interrupts both turns, verifies replacement audio at the far end
and hangs up. Use `bin/livetests run --only live_sip_cancel` for a separate
pre-answer cancellation check. It cancels the caller while the receiving
side is still ringing. Both owners must exit and both carrier records must
show that the call finished without an answer.

Use `bin/livetests run --only live_sip_room` to route a tagged Telnyx caller
into a Vxpipe room over TLS and SRTP. The test agent transfers the call
to a controlled loopback staff phone on a second service. The test
checks the private briefing, acceptance with the digit 1, room hangup
and completion of both Telnyx call records. The staff phone uses no
additional carrier number. This test uses the room test backend and
synthetic speech providers.

Use `bin/livetests run --only live_sip_loss` to inject a registration
expiry notification into the Gateway after verifying encrypted audio.
This simulates the notification while leaving TLS available for BYE.
The runner checks that Telnyx finished both calls. A real network outage
can prevent delivery of BYE and requires separate carrier verification.

Two opt-in tests publish a tenant Flow with the temporary SIP login saved
in an isolated database transaction. Both use simulated speech providers.

- `bin/livetests run --only live_sip_restart` stops the supervised trunk
  during an active call, allows BYE over TLS and registers the trunk again.
- `bin/livetests run --only live_sip_startup` holds the speech recognizer
  in startup while the caller hangs up after answer.

Each checks for a single call, a closed room, released media ports, an ended
leg and one terminal usage result. The test checks that call history excludes
the login and that telephony measurements come from local observations.

Use `bin/livetests run --only live_sip_mixed` to exercise both Telnyx
transports at once. This test needs the webhook endpoint and two tagged
numbers on the test application. Use the temporary number loan below if
both numbers are assigned to QA. The second number places a SIP call to
the first, where a different tenant receives it over Call Control and
WebSocket. The test checks the receiving room, tenant isolation and
teardown. The SIP owner waits for BYE confirmation. The runner checks
the receiving application’s completed carrier record for the exact number
pair and the Call Control cleanup checks the receiving handle independently.

A separate process monitors the attached legs, requests hangup on test
failure and enforces a 30-second deadline. Use `bin/livetests telnyx:hangup`
or `bin/livetests telephony:hangup` to request early termination. The running
test sends the SIP hangup. Ctrl+C requests the same teardown and waits for
the test before restoring routing. If the VM has already stopped, the CLI cannot send
BYE on its behalf. Direct SIP calls have no Call Control ID.

On exit the runner restores and verifies the original route
and polls Telnyx call records for this trunk and number pair. Allow time for
records to settle. An answered call requires records for both legs even if
a later assertion fails. If an unsuccessful dial never answered and produced
no records, the runner reports it as unconfirmed and preserves the test failure.
If confirmation fails, inspect the trunk in Telnyx before retrying. The next SIP run retries recovery first. To retry without placing
a call, run `bin/livetests telnyx:sip:restore`.

Use a dedicated, time-synchronized Linux host with Python 3, iproute2,
util-linux (`flock` and `setsid`) and a directly routed public
IPv4 address. Allow outbound TLS to Telnyx Europe on 5061 and encrypted media to
28000–28019. The test uses two active machine-tagged numbers on the same test
or QA application. Reserve a test window. No extra credentials, SIP settings,
number purchases or HTTP tunnel are needed for SIP-only tests.

The webhook phase starts and stops only tools it owns and uses existing carrier resources.
`telephony:provision` discovers/creates machine resources; number purchase requires
its explicit `--allow-purchase` flag and separate authorization for that expense.

Telnyx numbers available to the test runner carry two stable tags.
`vxpipe-<machine>` identifies the machine, and `vxp-<machine>-test` marks the
number as eligible for its live tests. Provisioning keeps eligible numbers
assigned to `vxpipe-<machine>-test` and fills missing roles from active,
unassigned numbers carrying both tags. The runner tags new purchases with both.
Caller and receiver IDs are saved in the local `telnyx-profile.json`. The
Tailscale node and outbound profile use `vxp-test-<machine>`.

For a scheduled test window, `bin/livetests telnyx:numbers plan` counts eligible
numbers on `vxpipe-<machine>-qa`. Borrowing routes their incoming calls to the
test application until restoration. Both tags and unrelated tags stay in place.
For an existing deployment, rename the two Telnyx Call Control applications in
place and apply both tags to the intended numbers before using the runner.

```bash
(
  set -e
  trap 'bin/livetests telnyx:numbers restore' EXIT
  bin/livetests telnyx:numbers borrow
  bin/livetests run --only live_telephony_caller_recovery apps/vxpipe_console/test/integration/live_telephony_test.exs
)
```

The `live_telephony_playback_retry` selection uses the same two-number window.
It submits a completed callback command again and checks for a second distinct
signed completion. A fresh command on the same leg confirms that playback
and webhook delivery still work.

The `live_telephony_recovery_elevenlabs` selection exercises a real Scribe
socket failure and listens for the repeat prompt on the other Telnyx leg.
It runs with machine-owned numbers. The coordinated handset procedure below
is an optional listening check for prompt wording, timing, and audibility.

For an unattended answered fallback transfer, borrow the machine-tagged Telnyx
numbers with the restoration trap above and select
`--only live_telephony_automated_recovery_transfer` on the same file. This test
uses the first pool number as both the machine caller ID and the inbound
number. The second pool number receives the transfer. It injects room-media loss,
checks reciprocal speech after bridge, and waits for terminal usage and cleanup.
`bin/livetests telnyx:inventory` shows account counts and pool eligibility.

Both transfer lanes opt in to recording and retain a WAV for each named track in
`tmp/live-telephony/<run>/<call>/<incarnation>/<track>-<artifact>.wav`. The runner prints the
run directory. Each file starts at the track’s first accepted sample and includes
silence across internal gaps. Earlier runs remain available after a
failed test. The checkout already ignores `tmp/`. The original room's recording
ends when that room shuts down. In an automated transfer the machine caller
can continue recording carrier playback and the bridged conversation.

For a coordinated handset transfer window, set `VXPIPE_LIVE_HANDSET_WINDOW=1`
and select `--only live_telephony_handset_recovery_transfer` on the same file.
The handset lane receives calls on the test pool's designated receiver and uses the other number as its transfer destination. The test prints the inbound number's last four digits. An operator calls from
a separate handset and says “transfer test” after the greeting. The first dial
rings out. When the test reports ready for the second call, the operator calls
again and repeats the phrase. After the destination greeting, the operator
says “bridge test” to verify audio crossed the human bridge. Both destination
scenarios use the other machine-owned number. After hangup the runner waits
for managed cleanup and checks the original call's stored carrier usage. The
caller and linked destination each need one terminal observation from a
distinct carrier event in the same session. Ring-out expects a failed
destination attempt and an answered bridge expects a successful one.

After ring-out has passed, set `VXPIPE_LIVE_HANDSET_WINDOW=repeat_and_transfer`
with the same test selector to exercise recognition recovery and the answered
transfer on a single call. Say “transfer test” once after the greeting. As soon
as the agent says “You can interrupt me now,” speak over the rest of the
acknowledgment and ask “Do you service commercial properties?”
The runner closes the recognizer on that next open turn. Repeat the question
when prompted. Say “transfer now” after hearing one answer, then say “bridge
test” after the destination greeting. The runner checks the recovered turn,
one completed agent answer correlated to the question, and speech crossing the
carrier bridge. Record which prompts the caller actually heard, any overlap,
and the perceived silence separately.

For the caller-abandonment check, use `VXPIPE_LIVE_HANDSET_WINDOW=hangup_during_ring`
with the same selector. Call only when the runner announces readiness, say
“transfer test,” and stay connected through the transfer announcement. Hang up
when the operator signals that Telnyx has identified the linked destination leg.
The destination remains unanswered. The runner checks the abandonment journal
entry, final usage for both legs and completed cleanup. A bridge or callback
announcement fails this case.

A private journal records the original application IDs and number IDs before the
first assignment changes. After an interrupted run, use `restore` from the same
machine and branch. Each switch verifies the live application names, number tags
and assignment. A third-party reassignment requires operator reconciliation.

Live work reserves the named Git branch across checkouts. Before switching away,
finish live activity and run `bin/livetests release`. A failed test retains the
reservation. Read-only status commands remain available to other branches.

After an interrupted run, `bin/livetests telephony:hangup` ends calls associated
with this machine's provisioned test numbers. Carrier-specific variants are
`telnyx:hangup` and `twilio:hangup`. The optional `--all-calls` expands to unrelated
account calls too; it is not routine test cleanup. Test teardown also retains
and verifies the exact carrier handles it allocated.

Check both dial directions, ringing timeout, reciprocal audio, private acceptance,
selective destination hangup and natural archive closure. Controlled decoded media
does not establish what a person heard on a phone.

## Call recording media

The Matroska endpoint contract (`GET .../calls/:call_id/recording.mka`) is
covered at two levels. The endpoint test uses real tenant-scoped persistence:
two bootstrapped tenants, artifacts stored under one call, and the same call
id requested under the other tenant must return the generic 404. The S3 test
downloads through the production `S3ObjectReader` against a loopback
S3-compatible server and verifies an HTTP range straddling an audio block
boundary byte-for-byte.

The S3 test needs a local moto server and is excluded from the default suite:

```shell
moto_server -p 18764
VXPIPE_TEST_S3_ENDPOINT_URL=http://127.0.0.1:18764 mix test \
  apps/vxpipe_console/test/integration/recording_matroska_s3_test.exs --include integration --only s3
```

`VXPIPE_TEST_S3_ENDPOINT_URL` defaults to `http://127.0.0.1:18764`, so the
first command alone suffices for a server on the default loopback port. Each
run creates a unique bucket and deletes it with its objects on exit. `ffprobe`
is optional: when present, track codec and title assertions run, and
`VXPIPE_MATROSKA_EXPORT_PATH` keeps a copy of the download for manual
inspection. This lane never touches the protected live-provider credential
file.

## MCP protocols

Outbound protocol lanes use the pinned `2025-11-25` profile and committed dependency
revision/patch:

```shell
bin/test-mcp-conformance
bin/test-mcp-sse-recovery
bin/test-mcp-everything
bin/test-shared-tools
```

The conformance runner pins release 0.1.16. Its initialize scenario applies a
fixture correction so the server acknowledges `notifications/initialized` with
HTTP 202 and an empty body, as required by the [Streamable HTTP specification](https://modelcontextprotocol.io/specification/2025-11-25/basic/transports#sending-messages-to-the-server).
The tools-call scenario uses the original fixture. The SSE recovery runner
corrects the protocol revision offered by its fixture. Report initialize and
SSE recovery as corrected-fixture results. Everything checks a pinned reference
server and selected tools.

For inbound platform MCP, cache the runner's exact tools, then run its acceptance:

```shell
npm exec --yes \
  --package=@modelcontextprotocol/conformance@0.1.16 \
  --package=@modelcontextprotocol/sdk@1.30.0 \
  -- node --version
bin/test-platform-mcp
```

This uses isolated loopback Gateway, mounted Gateway and Console endpoints with
real synthetic persisted OAuth authority. Run serially with database tests because
the fixture owns a shared SQL sandbox transaction. It exercises protocol tools,
permission filtering, revocation and prepared-call operations, not real media.

Saved-MCP acceptance additionally covers static/OAuth browser workflows, catalog
pinning, current request credentials, independent-node renewal, admitted calls,
transfer and teardown. Use the relevant existing Console/Persistence/Engine
integration tests; record exactly which boundary passed.

## Formal verification

Verify every behavior change with [Lynx](https://github.com/josevalim/lynx).
Install [Elan](https://lean-lang.org/install/) and put its tools on `PATH`.
Run `bin/setup --with-lynx` once to install the version pinned in
[`lean-toolchain`](../../../lean-toolchain) and build and run the laws.
For subsequent checks, run the following from the umbrella root.

```shell
bin/verify-lynx
```

The runner builds the Lynx prover and selects `:laws` in every app’s
`test/laws/` directory. Plain `mix test` excludes these groups and needs no
Lean installation. To add a lane, declare Lynx as a test-only dependency
in the owning app following [Gateway](../../../apps/vxpipe_gateway/mix.exs),
exclude `:laws` in its test helper and use `Lynx.Case` with `@moduletag :laws`.
Each group counts as one ExUnit test. Use `LYNX_DEBUG=lean LYNX_CACHE=0 bin/verify-lynx`
to see each law checked without cached proofs.

The [source gate laws](../../../apps/vxpipe_gateway/test/laws/source_gate_test.exs)
exercise the compiled Elixir module. A new gate admits media, a hold closes
admission, and arming admits exactly the active reference. The laws also
check held status, rejection of unstamped media after arming and rejection
of stale epochs after a hold and rearm.

The [Call Engine laws](../../../apps/vxpipe_call_engine/test/laws) cover
participant-owned speech. They check the real process key and participant
scope functions and use the real STS capability check during origin replacement.
The concurrent models cover registration and restart, delayed work after ID
reuse, temporary tree ownership and shutdown, and monitor and policy release
before retirement. Transfer cases check destination visibility and cancellation,
private STT promotion, attachment changes and STS completion acknowledgement.

Each concurrent scenario has a 96-transition budget and a minimum translation
depth of eight. Module docs map the models to the implementation. The models
assume atomic name resolution, serialized room callbacks and responsive policy
calls. They do not prove recovery from registry loss or arbitrary provider
failures. Plain `mix test` exercises the adapter and real supervision trees in
[ProcessNamesTest](../../../apps/vxpipe_call_engine/test/vxpipe/call_engine/process_names_test.exs)
and [ParticipantSupervisorTest](../../../apps/vxpipe_call_engine/test/vxpipe/call_engine/participant_supervisor_test.exs).
Keep these law modules synchronous so only one proof group runs at a time.

For pure code, Lean checks the translated implementation for every input
satisfying `requires:`. Keep these conditions minimal and demonstrate that
a deliberate mutation fails. Concurrent laws cover modeled interleavings
within their stated step budget. A `reaches:` counterexample establishes
one possible execution. Neither technique establishes behavior outside
the translated code and model assumptions. Where Lynx 0.2 cannot translate
an OTP boundary such as Registry, ETS, Supervisor or DynamicSupervisor,
document the assumptions, prove a faithful protocol model and exercise
the actual boundary with runtime tests.

## Bounded load checks and evidence

`bin/sts-call-load smoke` runs the comparative local lane; `measured` requires a
quiet window without competing compiles/tests. It compares real compiled room
paths with synthetic model/audio workloads, including overlapping turns, failure
isolation and cleanup. The LLM + TTS scenario feeds prerecorded speech and silence to
the human caller’s real Silero VAD and uses a local Scribe transport fixture for
transcription. The two Morse speech-to-speech scenarios supply native transcripts.
Duplex models continuous output with provider-owned overlap. Turn-based speech
models room-owned playback interruption. Keep latency samples, drop counts and host/scheduler details.

In the LLM scenario, the caller starts the interruption after the second final
transcript and the first actual playback frame. The previous feeder acknowledges
its last packet and the runner binds the caller, agent and sink onset IDs before
starting the third utterance. Remaining silence moves to the end of that utterance.
Surviving calls still send 840 packets, and the faulted room sends 630. The report's
`barge_probe` gives the time from playback start to the first interrupting packet
at submission, and from that packet to the sink interrupt. A missed injection
window and a reply that finishes after injection produce distinct trial failures.

Each feeder batches acceptance timings in memory and reports them at the end of
its input. One sampler walks the active rooms, waits 100 ms after each sweep,
and records queue and memory peaks plus the number of snapshots per room.
These are sampled peaks. Cleanup still monitors each child. The JSON report
is written after the workload, so collecting it requires no per-packet logging.

These measurements are regression evidence, not hosted model latency, production
capacity or carrier audibility. A small sample's p99 may simply be its maximum.
Do not weaken deadlines or remove failure assertions to make a load run pass.

Record commands, outcomes, failures and limitations in labnotes. Milestone checkboxes
mean their acceptance gates passed; a design review or a Storybook approval does
not complete implementation.

### Dedicated cloud room capacity

Build the benchmark image on a prepared Linux checkout with
`scripts/bench/cloud/build-image vxpipe-room-bench:local`. The Hetzner launcher
`scripts/bench/cloud/run-hetzner vxpipe-room-bench:local ./cpx22-results`
creates a fresh Ubuntu LTS VM, runs all three scenarios, retrieves the results
and destroys that run’s server. For an existing dedicated VM on another cloud,
use `scripts/bench/cloud/run-on-host`. The benchmark uses all available Docker
host CPUs and memory and records the observed scheduler and Silero worker counts.

### Isolated Silero performance

Caller-local VAD and manual Scribe share a supervised worker pool. The pool
chooses workers from CPU affinity, container CPU bandwidth and available BEAM dirty
I/O schedulers when it starts. Each caller keeps its own recurrent state. A
worker can run up to 16 ready windows from separate streams in one call to the standard Ortex inference API.
The startup log and `Vxpipe.CallEngine.Speech.Silero.Pool.status/0` report the
selected worker count. Model loading starts on demand.

The isolated runner in [scripts/qa/bench/silero.exs](../../../scripts/qa/bench/silero.exs)
uses the packaged CPU model and starts a fresh set of streams per invocation.
Run it in a disposable Linux release container with cgroup v2, two CPUs and 2 GiB
of memory. Mount the script, the short-answer PCM fixture, and a writable output
directory. For example, with the QA release at `/app`:

```sh
SILERO_VARIANT=cap16 SILERO_WORKLOAD=sync SILERO_STREAMS=100 \
SILERO_PCM=/fixtures/short_answer_16k_mono_s16le.pcm \
SILERO_TRACE=/results/sync-cap16.f32 \
ERL_FLAGS='+S 2:2 +SDio 2' \
/app/bin/vxpipe eval 'Code.require_file("/bench/silero.exs")'
```

Compare `scalar`, `cap1` and `cap16` in separate fresh VMs with identical
inputs. The `round` workload synchronizes all streams for 96 rounds. The `sync`
and `spread` workloads send 30 seconds of 10 ms packets, either together or
phased over 32 ms. Each result includes latency percentiles, output counts,
cgroup CPU and memory, backlog, and pool batch sizes. Compare every float32
trace to the scalar run in stream order with a tolerance of 0.000001, and
check for identical decisions at both 0.5 and 0.35. The variant switch belongs
to this benchmark script and has no effect on normal release startup.
