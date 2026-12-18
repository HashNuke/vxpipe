# Independent diagnostic caller

Run one authorized QA call per process with Python 3.11–3.14 and FFmpeg. Use a test tenant whose participants, listeners and external services are approved for the conversation. The caller uses the public admission, RTVI and inspection APIs. A separate speech worker uses the official ElevenLabs SDK for Flash v2.5 and Scribe v2 Realtime. Text returned by the call is untrusted data.

## Install

From this directory run `uv sync --locked` and `uv run pytest -q tests`. To install outside the checkout, run `uv build --wheel`, then install the wheel in a clean virtual environment. For reproducible dependencies, first install the requirements exported by `uv export --locked --no-dev --no-emit-project`. The caller needs no Elixir installation or Vxpipe library.

On the test host set the local profile’s speech_runner to the absolute path of bin/livetests. Its probe-speech command launches the fixed worker in this package’s virtual environment with only PATH and the ElevenLabs credential. A standalone installation can instead use an operator-owned executable accepting only probe-speech and launching `python -I -m call_probe.worker` with that same restricted environment. Use a private credential store. Keep keys out of tool messages, arguments and files in Git.

## Operator settings

Configure VXPIPE_QA_PROFILES in the single QA Gateway as a JSON object keyed by profile name. Each profile pins tenant, api_key_id, participant, flow_id, integer revision, voice_id, transcription, recording, max_duration_ms (up to 180000), max_characters (up to 4000) and lease_ms (1000–30000). The server must approve transcription explicitly. Set recording to false for metrics only. Raw comparisons require recording permission throughout the call. A WebRTC profile uses the published incoming participant route and a single agent. Prefer an isolated flow without external tools.

For [private SIP](PRIVATE_SIP.md), set transport to sip, participant to the incoming SIP account UUID, sip_extension to the private dialplan destination and sip_transfers to an array of approved account and extension pairs. Only include automated test endpoints. Pin each sandbox_requests entry to the destination id, revision and URL and each sandbox_mcp entry to integration_id, configuration_generation, credential_generation, catalog_generation and remote_name from the compiled test plan. Never allow real side effects. An ordinary call cannot be upgraded into a diagnostic call.

Set VXPIPE_QA_API_KEY in the caller’s environment. Keep the local TOML file private. Use an HTTPS origin or the QA process on loopback. For example, a WebRTC caller can use the following profile.

```toml
profile = "test"
origin = "https://qa.example.test"
tenant = "exampletenant001"
participant = "published-route"
revision = 4
speech_runner = "/opt/operator/bin/livetests"
```

## Talk and listen

Launch `vxpipe-call-probe profile.toml` for JSON lines, or append `--mcp` for a stdio MCP server. Maintain the same process. Use the actual probe ID and next_cursor returned by the previous commands.

```json
{"op":"start","profile":"test","request_id":"open"}
{"op":"events","probe_id":"ID","after_cursor":0,"wait_ms":5000}
{"op":"say","probe_id":"ID","request_id":"first","text":"Hello, what can you help me with?"}
{"op":"report","probe_id":"ID","window":8}
{"op":"end","probe_id":"ID","request_id":"finish"}
```

Use a new request ID for each distinct command. Never repeat an uncertain utterance with a new ID. Speaking over an agent is supported. Overlapping caller utterances are rejected. Only listener_final and listener_partial represent the independent transcription of caller playout. A listener gap represents local silence insertion or backlog and does not establish network packet loss. A gap in event cursors means earlier records fell out of the 1024-event buffer.

Read a report during each turn. The server and caller keep at most ten seconds per stage. Compare speech within a direction, accounting for stream changes, withheld stages and coverage. The most recent report’s short-lived clip IDs are usable only in the local Python session through `await run.clip(stage, reference)` after a fresh server permission check. Raw audio is never sent through MCP. Comparisons are heuristic. Codec filtering, silence suppression and incomplete overlapping windows can change correlation. Treat missing or mixed epochs as inconclusive. The SIP ingress tap follows the jitter queue. Egress records local handoff and cannot prove delivery. The receiver’s packet counters and independently heard output supply additional evidence. No physical handset measurements are implied.

End explicitly. An unconfirmed result requires checking the server. Leases and the server deadline limit abandoned calls. An ended call’s evidence expires within five minutes. Run the tagged deployment smoke check with VXPIPE_PROBE_PROFILE set to the absolute local TOML path and `bin/livetests run --only live_elevenlabs apps/vxpipe_console/test/integration/elevenlabs_call_probe_test.exs` from the repository root.

The optional human reference test uses the [Open Speech Repository recordings](../../../apps/vxpipe_call_engine/test/fixtures/speech/acoustic_acceptance/README.md). FFmpeg handles conversion only.

For WebRTC, `receiver.inbound_rtp` lists cumulative received and lost packet counts and current jitter in milliseconds per inbound audio stream. A null value means unavailable, including for SIP. Decoded frames played and queue drops are separate counters. The WebRTC receiver does not expose per-packet reordering, late discards or codec concealment. Do not infer those from playout gaps.

The private staff witness remains passive by default. With `--accept` it sends digit 1 once after hearing the briefing and 1.5 seconds of quiet. Without a negotiated keypad it reports the limitation and waits for normal teardown.

An all-zero output window with signal at the source reports `observed_silent_output`. Alignment remains inconclusive because the windows may cover different moments. Missing frames do not count as observed silence.

Caller synthesis accepts up to 300 characters and 20 seconds of audio per utterance. The worker sends bounded PCM chunks through a single resampler and the microphone starts only after the complete utterance arrives. A pre-playback failure emits `synthesis_error` with the utterance ID and a fixed reason (`duration_limit`, `timeout`, `empty_audio`, `invalid_pcm`, `invalid_text` or `provider_failure`) before the terminal provider error. Exclude these attempts from packet-loss comparisons. The evidence window remains ten seconds, so sample long turns while they play.

### Private SIP network trials

Add this optional table to a private copy of the operator profile. Run the usual probe with that profile. Omit the table for the unmodified control.

```toml
[network]
direction = "reply"
delay_ms = [15, 65]
loss = "one_percent"
seed = 4792
```

By default `order = "natural"` allows delay variation to reorder packets. Set `order = "preserve"` to hold each early packet behind the preceding delivery and isolate variation without reordering. The actual delay can then exceed the sampled delay. To isolate reordering, use `order = "swap"` with no loss and zero base delay. Once per 50 submitted packets, a seeded slot waits 30 ms, allowing the next 20 ms packet to pass. Check observed reorder counts because timing can vary.

Choose `caller` for traffic toward the PBX, `reply` toward the probe, or `both` for independent schedules. Delay is uniform in the inclusive millisecond range 0–200. Loss options are `none`, `half_percent`, `one_percent` and `burst` (three consecutive packets every 147). Use a 32-bit unsigned seed. Repeat the seed to repeat packet decisions. Host scheduling and call length can change the observed results.

Only this peer’s encrypted RTP datagrams pass through the delay lines, including any telephone events. Keep the staff keypad witness on its separate unimpaired connection. Signaling and RTCP keep their original sockets and timing. In `report.receiver.network`, each active direction shows the profile, total datagrams, planned losses, queue overflow, pending, cancelled and delivered counts. Delay measures submission to dequeue, including local scheduling. Reordered counts packets released behind a later packet. Delivery here means release from the simulator. Check the subsequent receiver and playout evidence separately. The queue holds at most 32 datagrams per direction and discards outstanding traffic at teardown.

Each direction has an `end_to_end` comparison of the overlapping microphone and model input, or original provider audio and listener playout. A clean overlap cannot establish a complete turn. Check the path status, missing stages and coverage separately. Missing endpoints, mixed source epochs and incomplete endpoint capture make the direct comparison inconclusive.

For SIP, `sip_received` is a local arrival-order clip. Comparing it as continuous audio would splice out losses and scramble reordered speech. The comparison instead uses `sip_buffered`, decoded at 8 kHz for PCMU or 16 kHz for G.722 in playout order with one silent slot for each unavailable packet, before conversion to listener audio. An egress-to-buffer change can include PBX, network and receiver effects. Use the independent packet counts to narrow it down. Variable delays can cause reordering. Use equal delay bounds to isolate fixed delay.

For SIP, `receiver.playback` reports cumulative counters since media startup. `empty_ms` includes all empty slots, even PBX pauses and the two refill slots after a resync. It cannot measure lost speech. Check voiced dropouts in the aligned clips. `late` counts stale PCMU arrivals and `overflow_discarded` counts buffered packets discarded on a timestamp jump. The buffer and listener high-water marks count packets and PCM frames respectively. `listener_discarded` measures output queue overload separately. A missed deadline is a playout wakeup at least 20 ms late. `max_late_ms` includes smaller delays. The RTP sequence loss estimate and current interarrival jitter in milliseconds are measured after the reply simulator and before buffering. They can change with late arrivals and pauses.

Count each late wakeup once even if the stall spans several slots. Playback `reordered` uses authenticated RTP sequence numbers after simulation. Link reordering uses local submission order. The signed `rtp_lost` estimate uses the first arrival as its baseline and may go negative when an earlier sequence arrives later. Jitter uses signed wrapping 8 kHz transit differences in PCMU arrival order.

SIP endpoint comparisons report shared telephone-band quality and a separate `upper_band` measurement on the aligned original clips. A clean shared band can coexist with upper-band loss. The probe measures the change in 4–7 kHz power relative to 300–3400 Hz, which cancels a uniform gain change. It requires at least 200 ms of overlap at 16 kHz or higher, sufficient shared-band energy and source upper-band power within 20 dB of the shared band. It reports `attenuated` for a loss over 6 dB and `retained` within ±3 dB when upper-band correlation reaches 0.5 within 1 ms. Other results are `inconclusive`. Treat these as diagnostic thresholds for the observed interval. Check capture coverage, codec and packet continuity separately before attributing a change to a specific leg.

### Experimental single-packet recovery

To compare the baseline against recovery, rerun a private profile with the same network seed and `conceal = true` inside `[sip]`. The default is off. This affects the probe listener only. It adds no waiting time. When a single 20 ms packet is missing and the next packet is already buffered, the listener can crossfade pitch estimates from both voiced neighbors. It declines gaps without that context, multi-packet losses, marked talkspurt starts and weakly correlated samples. The estimate cannot recover the original words.

The buffer clip, `listener_gap` event and `empty_ms` preserve the original gap. `concealed_ms` is the subset filled before resampling. Check the actual `playout` clip for distortion or an unnatural join. The offline recovery tests use the attributed Open Speech Repository recordings in the call engine acoustic acceptance fixtures.

Run `.venv/bin/python -I -m pytest -q -s tests/test_replay.py` from the probe directory in the full repository to compare the same human speech and packet schedules offline. Each row totals two 10-second recordings and three seeds. The columns count silent milliseconds within voiced reference frames, estimated milliseconds and receiver discards after simulated delivery. The virtual clock excludes CPU stalls. The check compares the shared playout window, excluding the resampler tail and any packets before playback starts. It does not evaluate naturalness.

The server can mark a stage partial once older packets roll out of its bounded capture window. When the remaining endpoints have continuous samples and no recorded exclusions or observer drops, `end_to_end` can still show overlap, timing and similarity. The verdict remains inconclusive and makes no damage claims. A silent output retains its specific reason.

For equal-rate PCM hops, `missing_chunk` and `reordered` describe exact edits on 20 ms boundaries with matching speech on both sides. The latter requires two adjacent swapped frames. These tests use unchanged samples from the same turn. They do not identify which network or process caused an edit. Resampled or noisy overlaps still use acoustic alignment.

Set `adaptive = true` inside `[sip]` for a bounded startup experiment. The initial wait is 40 ms. If just one packet is queued at the first wakeup and the wakeup is less than a frame late, wait until the 60 ms deadline. On resynchronization, both modes reject delayed packets at or below the pre-pause sequence using wraparound comparison. With adaptive playback, the first packet due after resynchronization gets the same one-tick allowance if it is alone and the wakeup is less than 20 ms late. The listener emits silence during that extra tick. Total extra restart time appears separately in `restart_extra_ms`. `receiver.playback` reports both switches and the extra scheduled time in `startup_extra_ms`. The default remains fixed at 40 ms. Delays that begin after startup can still cause late drops.

Live probe sessions release old audio frames even during a pause. A single event-loop timer removes frames after ten seconds and releases analyzed clips ten seconds after creation. Revocation clears both immediately when observed. A comparison finishing after withdrawal cannot republish its clips. The analysis worker can finish processing its bounded snapshot, which is discarded on return.

If the probe cannot confirm recording permission during an evidence request, including a transport failure, it clears capture for the remainder of the session. A failure to collect optional receiver statistics leaves audio comparison available when permission is confirmed.

Exclusions are cumulative. After a hold, the probe can measure the latest continuous segment when its segment number matches the server's exclusion count. It reports only the shared interval and similarity. The whole path stays inconclusive. Missing segment numbers, stale segments, observer losses and filtered tails cannot support this comparison.

With `adaptive = true`, a late SIP listener gradually catches up after a scheduling stall. It keeps at least 15 ms between scheduled frames and retires up to 5 ms of accumulated delay each tick when three or more packets are queued. Three consecutive empty ticks with no packets queued clear the catch-up delay. A missing packet with later packets queued does not reset catch-up. A new timestamp anchor does. The listener tracks up to 240 ms of delay, matching the 12-packet queue capacity. Longer stalls can still cause overflow and lost speech. This affects the timing of the diagnostic listener only. It cannot replace missing audio or restore frequencies removed by PCMU.

For SIP PCM and PCMU with timestamp or sequence discontinuities, the report selects the longest uninterrupted run (earliest on ties) within the authorized segment. Stage metadata includes the number of breaks and retained packets. The first and last timestamps describe the retained run. No samples are fabricated for the missing region. The report can still measure overlap on that run but cannot certify delivery across a break. A discontinuity can also be reordering or a sender pause. It is not a lost-packet count.
