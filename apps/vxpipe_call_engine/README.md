# Vxpipe Call Engine

The `vxpipe_call_engine` OTP application owns Vxpipe's protocol-neutral call
lifecycle and processing runtime.

## Speech provider authoring

The [speech integration guide](../../docs/en/development/providers-and-integrations.md) defines the public STT and
TTS behaviours, descriptor and event rules, private credential flow, bounded audio credit,
cancellation lifecycle, closed production registration, and exact conformance commands. Its
complete minimal TTS provider is compiled from test support and run by the shared contract suite.
The [provider comparison](https://github.com/HashNuke/notes/blob/main/vxpipe/labnotes/20260919-0858-speech-provider-comparison.md) explains which request,
streaming, batching, segment and turn-detection shapes fit the current contracts and which modes
remain separate or deferred.

## Standalone semantic Morse recognition

The experimental scoped implementation of [simpler speech integrations](https://github.com/HashNuke/notes/blob/main/vxpipe/milestones/simpler-speech-integrations.md)
provides a native STT session without a socket or JSON. From this application's directory,
start `MIX_ENV=test iex -S mix` and paste this example. It constructs an independent Morse
dot plus an end gap; it does not use the Morse encoder to supply its expected result.

The [original startup-isolation defect](https://github.com/HashNuke/notes/blob/main/vxpipe/labnotes/20260919-1124-speech-startup-isolation.md) and latency
measurements remain recorded. The new API requires the explicit local scopes described in
the [ownership plan](../../docs/en/development/speech-runtime.md); its isolated held-start and
adoption tests pass. Checkpoints R and A are accepted; native TTS D has completed its standalone
slices, and room STT integration is in progress. See the
[native STT verification](https://github.com/HashNuke/notes/blob/main/vxpipe/labnotes/20260919-1348-native-stt-contract.md) for contract, load and regression
evidence.
The [scoped room experiment](https://github.com/HashNuke/notes/blob/main/vxpipe/labnotes/20260919-1124-scoped-speech-experiment.md) supplies a separate test-only
prototype and reproducible paired load checks for policy, turns, output and interruption.

```elixir
alias Vxpipe.CallEngine.Provider.MorseCodeSTT.Session, as: MorseSession
alias Vxpipe.CallEngine.Speech.{CapabilityTree, Event, Session}

{:ok, supervisor} = Supervisor.start_link(
  [{CapabilityTree, owner: self()}],
  strategy: :one_for_one,
  name: Vxpipe.SpeechExample
)
[{CapabilityTree, tree, :supervisor, _modules}] = Supervisor.which_children(supervisor)
scope = CapabilityTree.scope(tree)
{:ok, session, :starting} = Session.start(scope, provider: MorseSession)

receive do
  {:vxpipe_speech, %Event{session: ^session, kind: :ready} = event} ->
    :ok = Session.ack(session, event)
end

# Default format: 16 kHz mono signed little-endian PCM, 60 ms per Morse unit.
dot = for i <- 0..959, into: <<>> do
  sample = if rem(div(i, 11), 2) == 0, do: 3_000, else: -3_000
  <<sample::signed-little-16>>
end

end_gap = :binary.copy(<<0, 0>>, 14 * 960)
:ok = Session.push_audio(session, dot <> end_gap)

for _ <- 1..3 do
  receive do
    {:vxpipe_speech, %Event{session: ^session} = event} ->
      :ok = Session.ack(session, event)
      {event.kind, event.text}
  end
end
# => [{:speech_started, nil}, {:transcript, "E"}, {:turn_ended, "E"}]

:ok = Session.close(session)
Supervisor.stop(supervisor)
```

This recognizes Morse tones, not human speech. Supported rates are 8, 16, 24 and 48 kHz;
input is raw mono signed little-endian linear16, without a WAV header or resampling.
Odd chunk boundaries are supported. Empty chunks and chunks above 131,072 bytes are rejected.
The current consumer submits input and acknowledges events; it and the lifetime owner can
close the active session. A preparation lease loses close authority after adoption. The consumer
must validate each envelope with `Session.ack/2` before consuming its text; duplicate, stale
or modified events fail acknowledgement. The channel keeps one event in the owner's mailbox
and at most 32 pending events, each with at most 4,096 transcript bytes. A slow consumer that
exhausts this allowance receives `{:vxpipe_speech_closed, session, :event_overflow}` and must
retire the session. There is no automatic retry or replay.

Initialization and commands default to five-second deadlines; startup includes local admission
wait and required adoption, and settles when activation succeeds. `call_timeout` accepts
1–5,000 ms; each later operation carries one deadline through its queue and completion.
Input uses one persistent local worker; success means provider acceptance. A queued timeout
leaves the allocation usable, while an admitted timeout retires it. Close returns success only
after authoritative cancellation and observed tree teardown (or cancellation before creation).
A timed-out adoption that already committed is retired safely; it cannot deliver late readiness.
`{:error, :busy}` means this chunk was not accepted; existing provider work remains valid.
There is no automatic resubmission. Recognition can finish after acceptance; the consumer can
record that acceptance with the existing usage tracker, retaining it on later failure.
Standalone Session does not emit usage observations; room wiring belongs to checkpoint B.
Input age starts at API entry; captured-frame age remains the upstream ingress's responsibility.
Descriptor metadata is validated before
provider startup, and emitted readiness/endpointing must match its declared evidence.
See [deadline and fault evidence](https://github.com/HashNuke/notes/blob/main/vxpipe/labnotes/20260919-1312-speech-deadline-evidence.md). Owner loss, failed commands and
explicit close tear down owned work; close discards incomplete speech rather than inventing
a final transcript. A local ready event means initialized, and turn end means the decoder
observed its configured silence gap. The descriptor reports locally measured usage without
a fabricated hosted request ID. Existing room providers are migrated in subsequent checkpoints.

## Standalone semantic Morse synthesis

Run the native TTS example from this application directory. Give it supported Morse text and
an output path outside version control:

```shell
MIX_ENV=test mix run examples/native_morse_tts.exs "SOS" /tmp/vxpipe-morse-sos.wav
```

The example uses the semantic `Speech.Session` API, validates and credits every PCM envelope,
checks the provider descriptor, and wraps the drained raw stream in a standard RIFF/WAVE header.
Its fixed format is 16 kHz, mono, signed little-endian linear PCM with 16-bit samples. The local
Morse provider uses a 700 Hz tone, 60 ms Morse unit, and amplitude 2,048 (6.25% of signed-16 peak).
It synthesizes Morse tones rather than human speech. Generated WAV files are demonstration
artifacts; write them to `/tmp` or another ignored output directory and listen at a conservative
device volume.

An opt-in local timing lane measures first audio, generation completion, and completion of a
controlled sink clock separately:

```shell
MIX_ENV=test mix run bench/tts_latency.exs /tmp/vxpipe-tts-latency.json 4 10
```

The final two arguments are concurrency and rounds per worker. Concurrency cannot exceed half of
the BEAM's online schedulers, and the lane never runs in the default test suite. The sink clock
schedules completion from the accepted PCM duration; it does not use an audio device and does not
measure acoustic, browser, carrier, hosted-provider, or network latency. Use it as a bounded local
processing diagnostic rather than a machine capacity claim.

Its first vertical slice accepts a `Vxpipe.CallEngine.Command.CreateRoom`, starts
a room incarnation through the named `Vxpipe.CallEngine.RoomSupervisor`, and
returns a `Vxpipe.CallEngine.Room.Snapshot`. The room authority is a significant,
temporary child: its termination ends that incarnation instead of independently
restarting authoritative state.

The next slice accepts `Vxpipe.CallEngine.Command.JoinParticipant` for a live
room. The room authority serializes admission and starts each temporary
participant supervisor under the room incarnation's dynamic participant supervisor.
The participant supervisor registers its immutable snapshot in the room
registry. A public lookup checks that the room has committed that exact
supervisor, so a private transfer destination stays hidden until handoff.

Each participant has a `ParticipantCapabilitySupervisor` for temporary speech
trees. The human owns connection STT and any private briefing voice. The agent
owns conversational TTS or native STS. Entry keeps its dedicated opening
supervisor. See [speech ownership](../../docs/en/development/speech-runtime.md#ownership-and-startup)
for handoff and retirement behavior.

Development rooms can also resolve a deterministic text agent. Its agent
participant uses the normal participant supervisor, while its responder runs as
a separate capability under the room's dynamic capability supervisor. Attached
connections can submit protocol-neutral `SendText` commands and receive targeted,
room-sequenced participant-turn, `TextOutput`, and `AgentTurnCompleted` events.
The engine still has no dependency on the gateway or RTVI.

The first audio slice adds one speech-to-text capability and bounded media
ingress per attached human connection. It accepts protocol-neutral Opus frames,
streams them through the Deepgram Flux adapter, and admits normalized turn and
replacement-transcription signals into the room authority. Only Flux
`EndOfTurn` commits the audio turn and dispatches its final text to the
selected agent. Provider I/O and raw audio remain outside the room-authority
mailbox, and the engine still contains no WebRTC or RTVI types.

The output slice adds one persistent, bounded text-to-speech capability for the
agent participant. Agent text is sent to Deepgram Flux TTS and normalized as
48 kHz mono linear16 frames delivered directly to the authorized connection's
opaque output sink. Raw audio still bypasses the room authority. Provider
completion and sink playout completion are distinct; room-sequenced agent
speaking/completion events follow sink acknowledgements.

Inline agent flows select a provider-neutral conversational model and prompt.
Hosted Google selections resolve tenant credentials and use ReqLLM internally;
local fixtures require no provider key. Agent Runtime retains bounded conversation
history and serializes provider work outside the room authority.
Generation errors fail only their correlated turn and leave the room available.
Generated text reuses the existing optional TTS and completion path.

The spoken-barge-in slice keeps provider turn detection separate from raw media
transport. An authenticated STT capability's normalized `StartOfTurn` signal
uses a protocol-neutral interrupter identity to cancel older model, synthesis,
and playout work before the participant audio turn begins. `EndOfTurn` commits
that same turn without repeating interruption. The engine runs no local VAD and
still contains no WebRTC or RTVI types.

The flow-driven compiler's current schema is `20260915.01`. It selects upstream
providers and provider-local models inline, with tenant credentials supplied at capability
creation through an injected source. See [inline selections](../../docs/en/usage/flows/telephony-and-models.md#models-and-speech). It retains web human transfer
destinations alongside the normal call-wide `media_policy` and each participant's optional
`while_present` contribution. A human transfer destination uses an exact web
`receive`/`transfer` connection intent, may configure one fixed `transfer_notice`, and makes the
generated transfer tool require a bounded private briefing reason. Each independently
optional policy field preserves omission as `:inherit`; explicit audio/transcript route maps are
complete direct participant-key allowlists, including meaningful empty maps and recipient arrays.
Unknown or duplicate references and malformed storage booleans fail at their exact flow path.
Compilation pins every route to runtime participant IDs so later admission and media enforcement do
not reinterpret public JSON. This checkpoint does not yet apply or intersect those policies at
runtime. Planned rooms now supervise a separate, significant media-policy authority. It owns the
pinned policy catalog, authoritative presence contributions, monotonic policy revision, and current
effective intersection. Participant commit applies its contribution before Room Authority records
membership; transport detach does not clear presence, while authoritative participant exit removes
only that participant's contribution. Losing the policy authority ends the room rather than
continuing without privacy state. Mixer, transcript, and archive enforcement remain incomplete.

The same schema adds provider-neutral phone connection intent without storing provider credentials
or command payloads. A configured service string may receive one literal E.164 number or dial
exactly one literal E.164 number or direct `number_from_variable` reference. Dial admission defaults
to `transfer`; web remains receive-only. A variable-backed destination must reference a declared
string-compatible variable, and no agent may have write access to that routing section. The model
continues to select only a compiler-allowlisted participant ref, never a service or number. This is
the definition/compiler boundary; provider adapters and live phone legs are implemented by the
telephony milestone rather than inferred from accepting the schema.

The schema also accepts validated flow-local participant transfer allowlists, derives one
private default-blocking transfer binding for each non-empty list, and pins the call-level total
transfer-attempt deadline. Transfer-capable
activations ensure their supervised tool timeout encloses that configured budget. Destination setup
runs under a separate room-owned task supervisor, leaving Room Authority responsive while it
prepares the agent and selected TTS. Room Authority reauthorizes the source and destination at
commit, retains the source through preparation, cleans up failure/expiry, rejects late results,
then routes successful later turns through the destination and tears the source subtree down.
Every successful transfer to an agent starts a fresh conversation with its own instructions.
Each Agent Runtime generation receives a bounded projection of the destination's readable Call
Variables. Older flows may still contain `transfer_history` settings. The compiler resolves
these to `fresh`, and the same conversation boundary applies when executing an older prepared
plan. A private reason in a previously prepared transfer request goes only to a human destination
for its briefing. Re-entry preserves participant identity with a fresh activation. Failed
preparation has one bounded source-capability restoration attempt.
Schema `20260910.06` added inbound transfer history and selected projections; schema
`20260910.04` added the transfer allowlists and generated binding. Schema `20260910.03`
added explicitly selected platform
tools to the participant's unified `tools` map. The fixed initial catalog contains
`get_current_time` (with `get_datetime` as a requested alias for the same operation) and
immediate `hangup`; both time tools return the current date and time in the tenant timezone
(`UTC` by default, with DST where applicable). Local aliases and conversation mode are pinned into the resolved plan without
accepting modules from flow input. Schema `20260910.02` added
an optional, closed `opening_audio` source that is pinned into the resolved call plan. A text
source carries fixed text and a file source carries an HTTPS URL without embedded credentials or a fragment;
configured values are omitted from routine struct inspection. The preceding `20260910.01`
schema added a default-blocking conversation-admission policy to every tool binding. Only an explicit
`"conversation_mode":"non_blocking"` permits later caller turns while the submitted
operation remains pending. This is independent of execution placement: every operation is
handed to an independently supervised Call Engine worker. The schema retains the pinned
client tool-visibility policy from the earlier `20260909.01` shape. Trusted
hosts supply resource and tenant identity separately
from JSON-safe flow and invocation maps. The compiler validates a closed
supported participant/transport combinations and pins inline capability selections, host-tool bindings,
typed Call Variables schemas/grants/partial initial values, runtime participant
identities, call limits, and resolved participant-local visibility overrides into
a `ResolvedCallPlan`. Variable schemas use the
released closed subset and do not enforce `required` completeness. Plan startup now
rejects valid-but-deferred features before it creates a room or provider process.

The current flow schema puts the opening at `participants.__entry__.opening`.
For text, the compiler resolves Entry’s complete TTS override or the call default
into Entry’s participant capabilities. A file opening uses the bounded HTTPS/WAV
asset pipeline and requires no TTS. Caller text and audio stay gated until the
attached output sink confirms playout. A required playback failure ends the room.

Each flow-driven room with declared Call Variables starts one authoritative
`CallVariables` process beside `RoomAuthority`. Generated `read_variables`,
`update_variables`, and `update_variable` Actions call that owner directly with
engine-bound identity, section grants, revisions, schema checks, deadlines, and size bounds.
Readable values are refreshed into each model round without becoming conversation history;
accepted updates emit an exact private archival handoff but do not claim database durability.
Public tool events are hidden by default and are filtered to configured metadata or full
detail at the gateway before delivery. The trusted Console sample selects full visibility and
prefills a synthetic read-only order so this path can be exercised on the shared Phoenix port.

Flow-driven LLM agents run through the standalone `Vxpipe.AgentRuntime`; the Call
Engine no longer starts or depends on Jido. Each activation owns one request supervisor,
coordinator, `Tool.InvocationSupervisor`, invocation registry, and Agent Runtime Session under one
bounded one-for-all restart budget. A participant supervisor owns that activation unit, so
participant shutdown or an exhausted activation restart ends that participant subtree without
restarting the room.

An inline model capability pins its public provider, provider-local model, common options,
provider-specific options and credential binding name. Agent Runtime translates supported
Google selections to ReqLLM internally. A preparation worker resolves the tenant's private
credential snapshot; global provider credentials and transport settings cannot override the
selection. Missing/revoked credentials fail preparation. Fixtures are explicitly configured
under `agent_runtime: [fixture: {adapter, options}]` and need no provider credential.

Every model-requested host or Call Variables operation is submitted to a bounded temporary worker
under the active agent. `Tool.Invocation` owns one attempt, result bound, and deadline. The
authoritative registry retains accepted work through leased and explicitly consumed completion,
exposes only payload-free pending status, reconciles identical invocation IDs, and bounds active
capacity plus consumed-ID tombstones. No action executes inline in the Session, model request task,
or coordinator.

An omitted tool-binding conversation mode is blocking; explicit `non_blocking` permits later caller
turns while the same supervised worker runs. A blocking invocation finishes the current
acknowledgement round, then later caller input receives a deterministic hold without entering the
model. Non-blocking turns include the committed running acknowledgement and current safe pending
projection. Terminal outcomes enter the Session once as private engine-origin continuations.
Caller interruption stops stale speech/model output but does not cancel accepted tool workers;
participant/room shutdown terminates their local execution subtree.

Resolved platform tools use that same descriptor and invocation boundary, but their canonical
implementations come only from a closed Call Engine catalog. `hangup` returns a typed effect from
its worker; the invocation registry publishes ordered tool-start/completion facts before Room
Authority applies the effect and terminates the room. It never ends the call inline inside the
agent/runtime process or before the tool lifecycle can be archived.

`CreateRoom` supports empty rooms and deterministic text. Model and speech calls use a compiled
inline flow and `start_call`; the legacy model preset and automatic global speech readers
have been removed. Embedded fixture/Morse selections remain available without provider credentials.
See [credential reader boundaries](https://github.com/HashNuke/notes/blob/main/vxpipe/labnotes/20260915-1521-credential-reader-boundaries.md).

The coordinator leases each terminal tool result and delivers it to the Session as a private
observation. If the first model attempt consuming it reports provider unavailability before
emitting output, the Session retries that attempt once after 100 ms within the original deadline.
Caller interruption cancels the active request, including its backoff. The tool runs once across
both attempts. After exhaustion, the coordinator retains the observation, acknowledges the
registry record and stays available for the next caller turn. Playback settlement records
completed speech segments from a failed stream.

The engine emits payload-free `:telemetry` events for model request/first-output timing,
TTS first provider audio, safe model/STT/TTS provider failures, and background-tool admission,
terminal duration, completion handoff, and bounded worker/mailbox pressure. Its explicitly named
`Vxpipe.CallEngine.TelemetrySampler` periodically reports active room count, total BEAM
memory bytes, and run queue without entering a room callback. Configure the sampling cadence
under the call-engine application setting `telemetry: [sample_interval_ms: 1_000]`.
Durations use Erlang `:native` units; event names and exact observation boundaries are
documented in [the architecture](../../docs/en/development/architecture.md).
Runtime request cancellation is reported as a terminal `:cancelled` model outcome with its
first-output observation preserved; it is not counted as provider unavailability.

The optional `Vxpipe.CallEngine.Diagnostics.ModelFixture` is an application-configured
development boundary for exercising the same Agent Runtime coordinator, room events, optional
TTS, gateway projection, and Telemetry paths without a hosted model request. It supports
a fixed set of success, delayed success, provider failure, and invalid no-output outcomes.
An armed outcome is consumed atomically by one request and resets to the configured
default. The fixture is disabled in base configuration; its control never appears in a
flow, invocation, command, or RTVI message.

## Local Morse audio providers

`Vxpipe.CallEngine.Provider.MorseCodeSTT.Session` and `MorseCodeTTS.Session` are opt-in, in-process
implementations used for controlled audio. They encode and decode International Morse tones;
they do not recognize spoken language, run VAD, or use a hosted API. Register each session under
its speech setting's closed `:providers` map. Neither direction has a public transport setting.
The flow selects `%{provider: "morse", model: "morse"}` with optional public signal settings
under `options`; modules never enter flow input.

```elixir
speech_to_text: [
  providers: %{
    Vxpipe.CallEngine.Provider.MorseCodeSTT.Session => [
      enabled: true,
      media_ingress: [
        maximum_frames: 50,
        maximum_bytes: 262_144,
        maximum_age_ms: 2_000,
        maximum_consecutive_overflows: 5
      ]
    ]
  }
],
text_to_speech: [
  providers: %{
    Vxpipe.CallEngine.Provider.MorseCodeTTS.Session => [
      enabled: true,
      maximum_requests: 4
    ]
  }
]
```

The default speech queue accepts eight waiting sentences in addition to the one playing. A provider override such as the four above limits pending requests. When full, admission fails immediately. Longer answers may still reach that limit.

The direct signal format is signed 16-bit little-endian mono PCM. Supported sample rates are
8, 16, 24, and 48 kHz. Defaults are 16 kHz, a 700 Hz tone, amplitude 4,096, a 60 ms dot unit,
a 10 ms analysis window, 100 Hz frequency tolerance, and detection threshold 300. Dashes are
three units; gaps within a character, between characters, and between words are 1, 3, and 7
units. A local 14-unit trailing gap completes an utterance. Decoder timing accepts one analysis
window of tolerance. Default bounds are 256 UTF-8 input bytes, 8,388,608 generated/accepted
audio bytes, and 60 seconds per undecided utterance; invalid configuration, unsupported text,
wrong-frequency/malformed signals, and bound violations fail explicitly.

Text is uppercased, leading/trailing whitespace is removed, and runs of whitespace become one
word gap. The supported alphabet is `A-Z`, `0-9`, and `. , : ? ' - / ( ) " = + @`. No other
character is transliterated or silently removed. TTS emits acknowledged 20 ms frames at real
time by default and holds only one unacknowledged frame. Interruption discards the remaining
encoder generation. STT preserves state across arbitrary binary chunks, including a split PCM
sample, and emits a final turn only after its trailing gap or an explicit valid flush.

The deterministic integration proof is:

```shell
cd apps/vxpipe_call_engine
mix test test/vxpipe/call_engine/provider/morse_code/room_round_trip_test.exs
```

That test compiles a real call plan, injects independently chunked linear16 `SOS`, observes an
attributed transcript, runs a local model response, collects real TTS output, and independently
decodes it. It requires no speech credential or network access. Browser microphone audio is
currently Opus and is outside this decoder's direct-PCM contract; no lossy-codec, acoustic echo,
ordinary microphone, or general noise-robustness claim is made. Embedded hosts select Morse
explicitly in inline flows; the Console has no speech-profile switch.

## Embedded telemetry consumer

An application embedding the engine can attach its own collector directly, without
starting `vxpipe_gateway`, `vxpipe_console`, Phoenix, or a database. Depend on
`:telemetry` directly in the host application and use `Vxpipe.CallEngine.Telemetry.events/0`
as the complete current engine event list:

```elixir
defmodule MyApp.VxpipeTelemetry do
  @handler_id {__MODULE__, :call_engine}

  def attach(collector) do
    :telemetry.detach(@handler_id)

    :telemetry.attach_many(
      @handler_id,
      Vxpipe.CallEngine.Telemetry.events(),
      &__MODULE__.handle_event/4,
      collector
    )
  end

  def detach, do: :telemetry.detach(@handler_id)

  def handle_event(event, measurements, metadata, collector) do
    send(collector, {:vxpipe_telemetry, event, measurements, metadata})
    :ok
  end
end
```

Attach after the host collector starts, detach during orderly shutdown, and use a stable
handler ID so startup can remove a handler left by an earlier collector. The callback runs
in the process emitting the event, so it must only perform bounded local work. The receiving
collector must bound its mailbox or apply admission before forwarding data to a network,
database, or metrics backend. Durations are in Erlang `:native` units; convert them with
`System.convert_time_unit/3`. The exact measurements, bounded metadata, and observation
boundaries are listed in [the architecture](../../docs/en/development/architecture.md).

## Installation

If [available in Hex](https://hex.pm/docs/publish), the package can be installed
by adding `vxpipe_call_engine` to your list of dependencies in `mix.exs`:

```elixir
def deps do
  [
    {:vxpipe_call_engine, "~> 0.1.0"}
  ]
end
```

Documentation can be generated with [ExDoc](https://github.com/elixir-lang/ex_doc)
and published on [HexDocs](https://hexdocs.pm). Once published, the docs can
be found at <https://hexdocs.pm/vxpipe_call_engine>.
