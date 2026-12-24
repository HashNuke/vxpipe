---
title: Call details
description: Inspect a call's conversation, tool calls, transfers, guardrails, variables, recording and latency.
sidebar:
  order: 5
---

During an active call, Console refreshes the authorized history when new records arrive. Select **Filters → Tools → With details** and expand a pending tool to follow its outcome. Scroll up to read earlier messages and return to the bottom to follow new ones. The streaming indicator shows an open response. Speech activity reflects delivery events and does not establish which words a caller heard. If the connection drops, Console hides speech activity and checks for updates periodically until it reconnects.

Open a tenant's **Calls** to find a call, then open it for its pinned flow
revision, conversation, transcripts, tool outcomes, variables, usage and
recording. Call details reads the call's archived record, so it works after the
call has ended.

## Find a call

The tenant Calls directory shows **ongoing** or **ended**. Prepared calls count
as ongoing, so that label alone does not mean a caller joined.

Incoming phone calls show the caller’s number and outgoing calls show the dialed
number. WebRTC calls show **Web call**. In **Call Info**, the call ID appears below
the flow name and revision. Use the copy icon beside it to copy the full ID.
Times use the [tenant timezone](roles-and-tenants.md#tenant-name-and-timezone).

## Read the conversation

Inspection reads archived facts from PostgreSQL. An ongoing call may have newer
events than its persisted snapshot. `complete`, `incomplete` and `unconfirmed`
describe evidence, not a guess. Missing usage is not zero cost; a captured empty
tool result differs from a result that was not captured.

The conversation hides routine usage observations, playback progress/start/completion,
final transcription and turn-start/completion bookkeeping by default. Enable
**Technical events** in the conversation filters to inspect those records; this
works in both admin call details and the debug console. **Events** still controls
ordinary lifecycle activity, while **Logs** controls raw RTVI protocol events.
Messages, tool actions, failures and interruptions remain visible by default.
Filtering changes presentation only: archived evidence and Usage totals remain
intact. Large filtered conversations show 100 items per page.

## Audio quality

Open **Audio Quality** to compare samples received by Vxpipe with audio sent
to the other end. The tab appears when the call has measurements. Use
**Conversation → Filters** to show or hide it. Each leg can have multiple
streams. Local observations and reports from the remote receiver have
separate coverage intervals.

- **Missing packets** counts gaps in the observed sequence. Late packets can
  reduce that count. Compare the loss percentage over similar coverage periods.
- **Latest jitter** and **Peak jitter** describe variation in packet arrival
  timing. A large value alone cannot tell you how much delay a caller heard.
- **Buffer underruns** count interruptions to scheduled playback. **Missing
  audio** totals the duration of these interruptions. One 60 ms shortage may
  span three consecutive 20 ms frames.

A dash means unavailable. **Provisional** means the final sample has yet to
arrive. **Stale** means updates stopped and **Partial** indicates gaps in
coverage. Unsupported transport metrics remain unavailable. For example,
WebSocket audio alone cannot establish RTP packet loss.

## Recording and published details

Recordings and immutable call-detail publications are separate artifacts. They
require configured object storage and relevant capture permissions. A readable
inspection page does not imply a recording exists.

The header shows the published revision beside the flow name. Select the
shortened ID to copy the full call ID. If an icon follows the ID, hover over
it, focus it with the keyboard or tap it to see the details. One icon can
describe both a recording issue and a gap in history.

- **Incomplete recording** means some audio is missing.
- **Recorded with exclusions** means the recording policy excluded some audio.
- **Partial history** means messages or events may be missing.

Press Escape or select outside the explanation to close it.

When audio is available, select **Play recording** to hear the room sounds
and speakers together. Drag the slider or select an underlined timestamp on
a spoken line to jump to that turn. A paused player stays paused. Hover or
focus the timestamp to see local and UTC times. Only turns with a matching
speech event and recorded audio have a playback link. The position is based
on the archived speech start and may differ slightly from the first audible word.
If an agent pauses between sentences, the next timestamp can jump to the
first recorded frame of that sentence. Unrecorded turns have no playback link.

Use **Playback speed** to listen at 0.75× through 2×. **Download recording**
saves the original multitrack file. If playback fails, you can still download
the file when available. Calls without a recording show **Not recorded**.
Calls whose flow requested a recording the installation could not store
show **Recording unavailable**. See
[Recording](flows/recording.md) for the file format and how to turn recording on.

## Inspect keypad presses, transfers and variables

In the call's **Conversation** tab, each keypad press is its own item, such as
**Keypad press 6 by Caller**. Below it, the action appears in the tool call
format, for example **Transfer to Billing** or
**Set service_request.callback_requested = true**, with **Completed** or
**Failed**. An ignored press explains why: **No matching action**, **No one was
handling the call yet**, **The opening was still playing** or **A transfer was
already in progress**. Presses during the opening are shown under **Entry**.

An automatic transfer after an opening shows **Entry: opening finished**. When the Entry menu times out, a transfer to the default agent shows **Entry: no key pressed**. A timeout configured to hang up shows **Call ended: no key pressed**.
Keypad and agent transfer rows identify the trigger as
**Keypad: Key 9 pressed by Front desk**, or **Agent tool call**, which links to
the agent's tool call card. A staff member's press shows their participant name.

The **Variables** tab lists each declared variable. Select the link beside a
variable to see what last changed it. The target can be a keypad press, a tool
call, a **Data request response**, a **Data request decision cleared** event
or an **API update**. The link is disabled
when the source is unavailable, including for calls recorded before this feature.

For a [data request](flows/in-call-data-requests.md), the
tool call starts the lookup. The response in **Conversation** shows the
permitted changes and the decision when visible. If a single response changes
both `crm_info.acquired` and `customer.tier`, both links open the same response.
A later API edit of `customer.tier` moves its link. If the edit invalidates
identity evidence, the success field also links to the event that cleared
the decision. A retry can clear a previous decision in the same way.
Unchanged fields keep their links. A duplicate callback adds no history item.

## Inspect a guardrail failure

Open the call’s **Conversation** tab. A failed caller input stays in its original position. An unsent response and its proposed tools appear together with a red edge. Each indented card shows the questions that failed at that stage. Hover, focus or tap a result icon to see the recorded probability of Yes, its comparison with the configured threshold, and the required answer. At the threshold the inferred answer is Yes.

Open **Filters** to change the view. By default, Conversation shows messages, tool calls and failed checks. **Guardrails → All** includes passing questions. **Guardrails → Hide** hides withheld proposals and their unexecuted tools while keeping permitted caller transcripts and executed tools. **Tools → With details** expands the information available for executed calls. Logs and events have their own controls. **Reset to defaults** restores the initial selections.

Open **Metrics** and expand the participant’s **Decisions** row to inspect a check and its provider attempts. An evaluation can block a proposal even when its API request succeeded. A transport retry adds a request to the same check. A rewritten reply contributes to the conversational LLM. Gate delay and API request duration are measured separately. Reported tokens and settled costs appear when available, with costs in their original currency. Use the evaluation’s conversation link to return to its message or private activity.

Call-details JSON published with schema version `20261204.01` identifies the flow with `flow_id`, `flow_revision` and `flow_schema_version`. Previously published downloads keep their original schema version and checksum.

The published call-details JSON includes private `decisions` facts. Match question results, feedback dispatches and attempts by their recorded identities. The dispatch receipt records which feedback lines reached the model. The delivery record identifies the response that reached the caller. A denied or unknown storage interval withholds the question text, scores, feedback and draft. Older call histories can lack these records.

## Passive latency diagnostics

Collection is off by default. In **Installation → Diagnostics**, built-in Admin
and Superadmin browser users can save **Benchmark using Silero VAD**. This is a
separate setting from a call's operational VAD switch. Tenant membership, custom
roles, API keys and call join credentials do not grant permission to change it.
Existing tenant call-inspection permissions govern reading collected reports.
Installation URL controls remain Superadmin-only.

The persisted value is read when each new call starts. Existing calls keep that
choice until they end. On a failed or conflicting save, reload the setting before
retrying. Changing the setting does not delete earlier reports.

The browser acceptance calls verified both room-service and operational Silero
with Scribe. The reported durations and resource costs are informational.
[Verification evidence](https://github.com/HashNuke/notes/blob/main/vxpipe/labnotes/20261120-0423-vad-milestone-verification.md).

The first live acceptance profile is human ElevenLabs Scribe v2 Realtime input
over browser WebRTC with local Silero off and on. Offline fixtures do not establish
live support for other providers, models or transports. Automatic attachment
currently requires configured automatic Scribe v2 Realtime mode and validated
provider settings. Scribe may omit `commit_strategy` from its acknowledgement;
that omission is retained, while the configured mode is recorded separately. A
complete acknowledgement also remains supported. Other omissions, conflicting
values, unsupported models/providers and manual mode do not attach an observer.
Provider `vad` commit strategy is independent of local operational Silero, which
can be off or on.

### Which audio is observed

Each supported, accepted human STT input is independent. When it already uses local
operational Silero, diagnostics reuses its evidence without a second inference
pass. Otherwise a room-owned passive Silero observer supplies the evidence.
Provider-side VAD and turn markers are separate signals. Diagnostics does not
commit STT, choose when a conversational turn ends, or change the operational VAD
setting.

Two humans using STT have separate detector states. A human STT input remains
eligible when it also controls a speech-to-speech agent, but native
speech-to-speech-only input has no STT source to observe. Agent output and mixed
room audio are never diagnostic sources. A response-agent transfer preserves
observation only when the accepted source and STT allocation survive; a real
replacement starts a new observation.

### Read the timing evidence

Open the **Metrics** tab in call details or the debug view. Each observed human
has a **VAD** row below their STT row, with **EOT** (end-of-turn detection) and
**Barge-in** (barge-in stop delay) columns. Collapsed, a cell shows the median,
p95 and how many turns or interruptions had a valid value. Expand the row for one
value per human turn; a missing value shows its reason. Select a value for that
turn's landmarks, source/clock identity, uncertainty, acoustic segments and any
interrupted output. Several speech segments can belong to one conversational turn.

The info icon next to **VAD** opens the observation: its source, profile and
coverage, and **Speech outside recorded turns**, which lists unmatched segments
without inventing turns or response samples. **Participant VAD** means the
participant's own Silero produced the evidence; **Room VAD** means the room ran
Silero because the participant had none. Different sources or profiles for one
participant get separate VAD rows and are never pooled. Omitted-segment counts
indicate bounded evidence loss. A row reads at most four pages of turns and says
so when more exist.

| Display | Meaning |
| --- | --- |
| End-of-turn detection | Estimated acoustic speech end to receipt of the STT signal that completes the human turn. Includes silence detection, buffering and network time; an interim transcript alone is not this endpoint. |
| Barge-in stop delay | Estimated human speech onset during agent playback to the matching server playback-stop acknowledgement. Cancellation dispatch and provider cancellation completion are not the stop endpoint. |
| Dispatch | STT turn-end receipt to the room accepting the completed input turn. |
| Response text | Room input completion to the first matching published response text. This need not be the model's first token. |
| Audio start | First response text to acknowledged server audio egress. This does not prove playback at the caller's device or remote hearing. |
| Observer confirmation | Delay between the estimated acoustic end and the detector confirming that end. |

End-of-turn detection and barge-in stop delay are the primary measurements.
Dispatch, response text and audio start are supporting breakdowns. For a barge-in,
the interrupted output can belong to an earlier turn or an answer to another
human; select the value to inspect that output and participant identity. This
measurement uses the TTS playback acknowledgement. It does not measure native
speech-to-speech playback, and it cannot prove that the listener's device has
finished playing already-buffered audio.

A turn can appear with incomplete evidence before STT completes. Barge-in duration
stays unavailable until its source interval and a unique acoustic onset are proven.
Late detector confirmation revises the same record using the original onset
estimate. Ambiguous onset, missing playback acknowledgement or an unstarted output
never becomes a zero-duration sample.

Values display in `ms`; landmark offsets share one observation's clock origin.
Do not subtract offsets across observations. Missing stages are unavailable, not
zero. Tool-only or silent responses can have no text/audio stages. Local Silero
resets at provider settlement can leave an incomplete endpoint; diagnostics does
not fill that gap with provider markers or a second detector.

VAD summaries show median, p95 and valid counts for one participant and profile.
Unavailable values do not enter percentiles. Check the source, coverage and valid
counts before comparing results.

### Coverage, troubleshooting and retention

Coverage describes the selected observation window, not the whole call or the
accuracy of its detector. `collecting` has a fresh heartbeat; `complete` means a
closed window has no recorded coverage loss. `incomplete` reports known loss.
`unconfirmed` means current completeness cannot be established, for example a
stale heartbeat after a writer crash or uncertain clocks. No observation means
not collected; it does not prove a zero-latency call.

| Symptom | Check |
| --- | --- |
| No observations | Saved collection setting, human STT eligibility, supported/acknowledged provider profile, source permissions and diagnostic service availability. The setting is read at call start; enabling later affects subsequent calls. |
| Partial start or source changed | Collection began late, an STT/source allocation changed, or input continuity could not be proved. Compare separate observations without stitching their clocks. |
| Observer unavailable or overloaded | Model readiness, bounded source/inference capacity and dropped-frame counts. Keep ordinary call behavior separate from diagnostic health. |
| Lease expired | The source attachment expired, or a historical record used the retired settings lease. Current calls retain their initial setting; an unavailable initial settings read leaves that call disabled. |
| Pending or missing stored turns | Allow the bounded writer drain, then refresh. A storage failure can lose diagnostics while the call continues normally. |
| Stale heartbeat | Refresh the report and inspect diagnostic writer/service health. Do not reinterpret an unclosed running record as a complete observation. |

Persisted diagnostics contain timing, identities, observation profiles, segment
boundaries and loss counters, not raw PCM or transcript text. They are still
call-associated metadata: use the existing authorized call-inspection path and
avoid copying caller information into logs. Turning collection off preserves
existing evidence. Deleting the owning call cascades to its diagnostic runs and
turn records; this feature adds no independent retention schedule. Call recordings
and transcripts retain their own storage and access rules.

See [runtime ownership and verification](../development/speech-runtime.md#passive-latency-observation)
for implementation boundaries and test lanes.

## Common failures

| Symptom | Check |
| --- | --- |
| Startup rejects configuration | Variable names in the error, selected database alias, keyring JSON and key length, `APP_HOST`, signing secret length. Do not log secret values. |
| Credential save fails | Encryption keyring availability, tenant/write permission, required provider fields and database connectivity. |
| Credential test succeeds but call fails | Save the credential, select the intended binding/model, and check provider quota/capabilities. A credential probe is not call acceptance. |
| Call will not prepare | Published revision, route, selected credentials, MCP catalog/configuration generations and variable validation. |
| Browser joins but is silent | Microphone permission, chosen devices, ICE/media reachability, actual media connection, STT/TTS/model errors and output policy. HTTPS signaling alone is insufficient. |
| Phone call never arrives | Carrier number/application association, exact scoped webhook URL, verification credentials, published number route and public HTTPS. |
| Phone call connects without audio | WSS upgrade support, carrier media stream, codec negotiation and permission/readiness failures. |
| Transfer stalls | Allowed destination, destination readiness/acceptance, originating service, timeout and wait/cue completion. Inspect failure recovery before retrying. |
| Tool unavailable | Explicit selection, schema pin, participant authority, current connection status and supported model/session operations. |
| Tool times out after submission | Treat the external result as potentially unknown. Check the external system before repeating a mutation. |
| Catalog stale or reconnect required | Background job state, endpoint availability, current grant and authorization scopes. Refresh is not a substitute for new consent. |
| Object download fails | Exact call/artifact ownership, bucket configuration, object availability and storage credentials. |

Use call IDs and bounded error codes when correlating logs. Avoid copying caller
data, raw transcripts, tokens, headers or credential envelopes into diagnostics.
