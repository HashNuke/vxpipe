defmodule Vxpipe.CallEngine.Capability.SpeechToText.State do
  @moduledoc false

  alias Vxpipe.CallEngine.Diagnostics.{AudioTap, SourceDiscovery}
  alias Vxpipe.CallEngine.Media.AudioFrame
  alias Vxpipe.CallEngine.Capability.SpeechToText.PrivateAllocation
  alias Vxpipe.CallEngine.MediaPolicy.{Snapshot, SpeechToTextDemand}
  alias Vxpipe.CallEngine.Provider.SpeechToText.Signal
  alias Vxpipe.CallEngine.Readiness.Resource
  alias Vxpipe.CallEngine.Speech.{Allocation, Descriptor, Event, Session}

  @maximum_audio_bytes 131_072

  @derive {Inspect, only: [:identity, :provider_module, :readiness_status, :policy_revision]}
  @enforce_keys [
    :descriptor,
    :identity,
    :last_provider_sequence,
    :media_format,
    :next_turn_index,
    :owner,
    :policy,
    :policy_revision,
    :provider_module,
    :provider_options,
    :provider_private,
    :scope,
    :session,
    :turn_indexes,
    :usage,
    :usage_context
  ]
  defstruct @enforce_keys ++
              [
                diagnostic_tap: nil,
                diagnostic_probe: nil,
                stall_watch: nil,
                reported_stall: nil,
                caller_recovery_enabled?: false,
                acoustic_epoch: nil,
                last_activity: nil,
                diagnostic_source: nil,
                activity_agent_id: nil,
                readiness_generation: nil,
                readiness_status: :preparing,
                pending_policy: nil,
                private_allocation: nil,
                adopted_policy_token: nil
              ]

  @type t :: %__MODULE__{
          descriptor: Descriptor.t() | nil,
          activity_agent_id: String.t() | nil,
          identity: map(),
          last_provider_sequence: integer(),
          media_format: map(),
          next_turn_index: non_neg_integer(),
          owner: pid(),
          policy: Snapshot.t() | nil,
          policy_revision: non_neg_integer() | nil,
          private_allocation: PrivateAllocation.t() | nil,
          provider_module: module(),
          provider_options: term(),
          provider_private: keyword(),
          readiness_generation: reference(),
          readiness_status: :preparing | :ready | :failed,
          scope: Vxpipe.CallEngine.Speech.Scope.t() | nil,
          session: Vxpipe.CallEngine.Speech.Allocation.t() | nil,
          turn_indexes: %{optional(reference()) => non_neg_integer()},
          usage: nil | Vxpipe.CallEngine.Usage.SpeechToTextSession.t(),
          usage_context: nil | keyword()
        }

  @spec new(keyword()) ::
          {:ok, t()}
          | {:error, :invalid_initial_policy}
          | {:error, :invalid_preparation}
          | {:error, :provider_start_failed, module()}
  def new(options) do
    identity = %{
      tenant_id: Keyword.fetch!(options, :tenant_id),
      room_id: Keyword.fetch!(options, :room_id),
      incarnation_id: Keyword.fetch!(options, :incarnation_id),
      participant_id: Keyword.fetch!(options, :participant_id),
      connection_id: Keyword.fetch!(options, :connection_id)
    }

    owner = Keyword.fetch!(options, :owner)
    {provider_module, provider_options} = Keyword.fetch!(options, :provider)

    with {:ok, demanded?} <-
           initial_demand(
             options,
             identity.participant_id,
             Keyword.get(options, :activity_agent_id)
           ),
         {:ok, allocation} <- PrivateAllocation.new(options, identity.participant_id),
         {:ok, state} <-
           build_state(
             options,
             identity,
             owner,
             provider_module,
             provider_options,
             allocation,
             demanded?
           ) do
      {:ok, state}
    else
      {:error, reason} = error when reason in [:invalid_initial_policy, :invalid_preparation] ->
        error

      {:error, _reason} ->
        {:error, :provider_start_failed, provider_module}
    end
  end

  @spec send_audio(t(), AudioFrame.t()) ::
          :ok | {:error, :policy_denied | :unsupported_audio | :unavailable}
  def send_audio(%__MODULE__{} = state, %AudioFrame{} = frame) do
    cond do
      not supported_audio?(state, frame) ->
        {:error, :unsupported_audio}

      is_nil(state.session) or
          (state.caller_recovery_enabled? and state.readiness_status == :preparing) ->
        {:error, :policy_denied}

      true ->
        AudioTap.guard_input(
          state.diagnostic_tap,
          state.session.generation,
          diagnostic_intervals(state),
          frame
        )

        case push_frame(state, frame) do
          :ok ->
            _ = Vxpipe.CallEngine.Diagnostics.ProbeCapture.offer(:stt_accepted, frame)

            AudioTap.offer(
              state.diagnostic_tap,
              state.session.generation,
              diagnostic_intervals(state),
              frame
            )

            :ok

          {:error, reason} when reason in [:not_ready, :closed] ->
            {:error, :policy_denied}

          {:error, _reason} ->
            {:error, :unavailable}
        end
    end
  end

  defp push_frame(
         %__MODULE__{descriptor: %{frame_input?: true}} = state,
         frame
       ),
       do: Session.push_frame(state.session, frame)

  defp push_frame(state, frame), do: Session.push_audio(state.session, frame.payload)

  @spec audio_delivery_current?(t(), map() | nil) :: boolean()
  def audio_delivery_current?(%__MODULE__{policy: nil, activity_agent_id: nil}, _intervals),
    do: true

  def audio_delivery_current?(
        %__MODULE__{
          policy: %Snapshot{} = policy,
          session: %Allocation{generation: generation} = session,
          activity_agent_id: agent
        } = state,
        %{
          speech_to_text: stt,
          input: input,
          output: output,
          allocation_generation: origin_generation
        } = intervals
      )
      when is_binary(agent) and is_integer(stt) and stt >= 0 and
             is_integer(input) and input >= 0 and is_integer(output) and output >= 0 and
             map_size(intervals) == 4 do
    source = state.identity.participant_id

    origin_generation == generation and Allocation.valid?(session) and
      SpeechToTextDemand.required?(policy, source, agent) and
      delivery_intervals_current?(policy, source, stt, input, output)
  end

  def audio_delivery_current?(
        %__MODULE__{policy: %Snapshot{} = policy, activity_agent_id: nil} = state,
        %{speech_to_text: stt, input: input, output: output} = intervals
      )
      when is_integer(stt) and stt >= 0 and is_integer(input) and input >= 0 and
             is_integer(output) and output >= 0 and map_size(intervals) == 3 do
    source = state.identity.participant_id

    delivery_intervals_current?(policy, source, stt, input, output)
  end

  def audio_delivery_current?(%__MODULE__{}, _intervals), do: false

  @doc false
  def diagnostic_intervals(%__MODULE__{policy: nil}), do: nil

  def diagnostic_intervals(%__MODULE__{policy: policy, identity: identity}) do
    {Snapshot.interval(policy, :speech_to_text, identity.participant_id),
     Snapshot.interval(policy, :audio_input, identity.participant_id)}
  end

  defp delivery_intervals_current?(policy, source, stt, input, output) do
    stt == Snapshot.interval(policy, :speech_to_text, source) and
      input == Snapshot.interval(policy, :audio_input, source) and
      output == Snapshot.interval(policy, :audio_output, source)
  end

  @spec install_policy(t(), Snapshot.t()) ::
          {:ok, t()} | {:error, term(), t()}
  def install_policy(%__MODULE__{} = state, %Snapshot{} = snapshot) do
    case Snapshot.prepare(snapshot, state.policy) do
      {:ok, snapshot} -> apply_policy(state, snapshot)
      {:error, reason} -> {:error, reason, state}
    end
  end

  @doc false
  def input_binding(state) do
    {:ok, resource, status} = readiness(state)
    allocation_generation = allocation_generation(state.session, status)

    {:ok,
     %{
       identity: state.identity,
       media_format: Map.take(state.media_format, [:codec, :sample_rate, :channels]),
       resource: resource,
       status: status,
       allocation_generation: allocation_generation,
       audio_origin: audio_origin(state, status),
       activity_origin: activity_origin(state, status),
       policy_intervals: [state.policy_revision]
     }}
  end

  defp allocation_generation(%Allocation{generation: generation} = allocation, :ready) do
    if Allocation.valid?(allocation), do: generation
  end

  defp allocation_generation(_allocation, _status), do: nil

  defp audio_origin(
         %__MODULE__{session: session, policy: %Snapshot{} = policy} = state,
         :ready
       )
       when not is_nil(session) do
    source = state.identity.participant_id
    agent = state.activity_agent_id

    if is_binary(agent) and Allocation.valid?(session) and
         SpeechToTextDemand.required?(policy, source, agent) do
      %{
        allocation_generation: session.generation,
        audio_input_interval: Snapshot.interval(policy, :audio_input, source),
        audio_output_interval: Snapshot.interval(policy, :audio_output, source),
        agent_id: agent
      }
    end
  end

  defp audio_origin(_state, _status), do: nil

  defp activity_origin(%__MODULE__{policy: %Snapshot{} = policy} = state, status) do
    source = state.identity.participant_id

    if SpeechToTextDemand.activity_required?(policy, source, state.activity_agent_id),
      do: audio_origin(state, status)
  end

  defp activity_origin(_state, _status), do: nil

  @doc false
  def prepare_session(%__MODULE__{} = state, snapshot, deadline) do
    prepared =
      %{
        state
        | usage: nil,
          diagnostic_tap: nil,
          diagnostic_probe: nil,
          diagnostic_source: nil,
          pending_policy: nil,
          turn_indexes: %{},
          next_turn_index: 0
      }
      |> invalidate_readiness()
      |> put_policy(snapshot)

    start_prepared(prepared, deadline)
  end

  def prepared(%__MODULE__{session: session} = state, session, descriptor) do
    if descriptor == state.descriptor,
      do: {:ok, %{state | readiness_status: :ready}},
      else: {:error, :invalid_descriptor}
  end

  def prepared(%__MODULE__{}, _session, _descriptor), do: {:error, :stale_session}

  def event(
        %__MODULE__{session: session} = state,
        %Event{session: session} = event
      ) do
    with :ok <- Session.ack(session, event),
         {:ok, signal, state} <- semantic_signal(state, event) do
      {:ok, signal_provenance(signal, event, state), state}
    else
      _invalid -> {:error, :invalid_provider_event}
    end
  end

  def event(%__MODULE__{}, %Event{}), do: {:error, :stale_session}

  defp signal_provenance(signal, event, state) do
    source = state.identity.participant_id

    %{
      signal
      | allocation_generation: event.generation,
        turn_ref: event.turn_ref,
        audio_input_interval: source_interval(state.policy, :audio_input, source),
        audio_output_interval: source_interval(state.policy, :audio_output, source)
    }
  end

  defp source_interval(nil, _kind, _source), do: nil
  defp source_interval(policy, kind, source), do: Snapshot.interval(policy, kind, source)

  def adopt_prepared(%__MODULE__{session: session} = state, deadline) do
    case Session.adopt(session, self(), deadline) do
      :ok -> {:ok, state}
      {:error, _reason} -> {:error, :policy_not_ready}
    end
  end

  @doc false
  def retire_active(%__MODULE__{session: session} = state, deadline)
      when not is_nil(session) do
    AudioTap.close(state.diagnostic_tap)

    case Session.retire(session, deadline) do
      :ok ->
        state = state |> SourceDiscovery.cancel() |> cancel_stall_watch()

        retired = %{
          state
          | session: nil,
            diagnostic_tap: nil,
            turn_indexes: %{},
            next_turn_index: 0
        }

        {:ok, invalidate_readiness(retired)}

      {:error, _reason} = error ->
        error
    end
  end

  def retire_active(%__MODULE__{} = state, _deadline), do: {:ok, SourceDiscovery.cancel(state)}

  @spec close(t()) :: t()
  def close(%__MODULE__{session: session} = state) when not is_nil(session) do
    state = state |> SourceDiscovery.cancel() |> cancel_stall_watch()
    AudioTap.close(state.diagnostic_tap)
    _ = Session.close(session)

    %{
      state
      | session: nil,
        diagnostic_tap: nil,
        turn_indexes: %{},
        next_turn_index: 0,
        acoustic_epoch: nil,
        last_activity: nil
    }
    |> invalidate_readiness()
  end

  def close(%__MODULE__{} = state), do: SourceDiscovery.cancel(state)

  @spec readiness(t()) :: {:ok, Resource.t(), :preparing | :ready | :failed}
  def readiness(%__MODULE__{} = state) do
    resource = %Resource{
      kind: :speech_to_text,
      scope: {:participant, state.identity.participant_id},
      binding: state.identity.connection_id,
      instance: self(),
      generation: state.readiness_generation,
      configuration:
        Resource.signature({
          state.provider_module,
          state.media_format,
          state.descriptor.settings
        }),
      policy_interval: state.policy_revision,
      adapter: Vxpipe.CallEngine.Capability.SpeechToText
    }

    status =
      if state.readiness_status == :ready and is_nil(state.session),
        do: :preparing,
        else: state.readiness_status

    {:ok, resource, status}
  end

  defp invalidate_readiness(state) do
    %{
      state
      | readiness_generation: make_ref(),
        adopted_policy_token: nil,
        readiness_status: initial_status(state)
    }
  end

  defp apply_policy(%__MODULE__{policy: nil} = state, snapshot) do
    if demanded?(state, snapshot) and not active?(state) do
      replace_session(state, snapshot)
    else
      state = if demanded?(state, snapshot), do: state, else: close(state)
      {:ok, put_policy(state, snapshot)}
    end
  end

  defp apply_policy(%__MODULE__{} = state, snapshot) do
    if state.policy_revision ==
         Snapshot.interval(snapshot, :speech_to_text, state.identity.participant_id) and
         demanded?(state, state.policy) == demanded?(state, snapshot) and
         not activity_authority_changed?(state, snapshot) do
      {:ok, %{state | policy: snapshot}}
    else
      replace_session(state, snapshot)
    end
  end

  defp replace_session(state, snapshot) do
    state = close(state)

    if demanded?(state, snapshot) do
      case start_replacement(state) do
        {:ok, replacement} -> {:ok, put_policy(replacement, snapshot)}
        {:error, _reason} -> {:error, :provider_start_failed, state}
      end
    else
      {:ok, put_policy(state, snapshot)}
    end
  end

  defp put_policy(state, snapshot) do
    %{
      state
      | last_provider_sequence: -1,
        policy: snapshot,
        policy_revision:
          Snapshot.interval(snapshot, :speech_to_text, state.identity.participant_id)
    }
  end

  defp demanded?(state, snapshot) do
    SpeechToTextDemand.required?(
      snapshot,
      state.identity.participant_id,
      state.activity_agent_id
    )
  end

  defp activity_authority_changed?(state, snapshot) do
    SpeechToTextDemand.activity_authority_changed?(
      state.policy,
      snapshot,
      state.identity.participant_id,
      state.activity_agent_id
    )
  end

  defp supported_audio?(state, frame) do
    frame.tenant_id == state.identity.tenant_id and
      frame.room_id == state.identity.room_id and
      frame.incarnation_id == state.identity.incarnation_id and
      frame.participant_id == state.identity.participant_id and
      frame.connection_id == state.identity.connection_id and
      frame.codec == state.media_format.codec and
      frame.sample_rate == state.media_format.sample_rate and
      supported_channels?(state, frame.channels) and
      is_binary(frame.payload) and byte_size(frame.payload) > 0 and
      byte_size(frame.payload) <= @maximum_audio_bytes
  end

  defp initial_demand(options, participant_id, activity_agent_id) do
    case Keyword.fetch(options, :initial_policy) do
      :error ->
        {:ok, true}

      {:ok, snapshot} ->
        if Snapshot.valid?(snapshot),
          do: {:ok, SpeechToTextDemand.required?(snapshot, participant_id, activity_agent_id)},
          else: {:error, :invalid_initial_policy}
    end
  end

  defp build_state(
         options,
         identity,
         owner,
         provider_module,
         provider_options,
         allocation,
         demanded?
       ) do
    with nil <- Keyword.get(options, :transport),
         %Vxpipe.CallEngine.Speech.Scope{} = scope <- Keyword.get(options, :speech_scope),
         true <- Code.ensure_loaded?(provider_module),
         true <- function_exported?(provider_module, :configure, 1),
         {:ok, descriptor} <- provider_module.configure(provider_options),
         :ok <- Descriptor.validate_conversational_stt(descriptor),
         {:ok, session} <-
           start_native_session(
             demanded?,
             scope,
             provider_module,
             provider_options,
             Keyword.get(options, :provider_private, []),
             self()
           ) do
      {:ok,
       %__MODULE__{
         activity_agent_id: Keyword.get(options, :activity_agent_id),
         descriptor: descriptor,
         identity: identity,
         last_provider_sequence: -1,
         media_format: %{
           codec: descriptor.format.encoding,
           sample_rate: descriptor.format.sample_rate,
           channels: descriptor.format.channels
         },
         next_turn_index: 0,
         owner: owner,
         policy: nil,
         policy_revision: nil,
         private_allocation: allocation,
         provider_module: provider_module,
         provider_options: provider_options,
         provider_private: Keyword.get(options, :provider_private, []),
         readiness_generation: make_ref(),
         readiness_status: :preparing,
         scope: scope,
         session: session,
         turn_indexes: %{},
         usage: nil,
         usage_context: Keyword.get(options, :usage)
       }}
    else
      _invalid -> {:error, :provider_start_failed}
    end
  end

  defp start_native_session(false, _scope, _provider, _options, _private, _consumer),
    do: {:ok, nil}

  defp start_native_session(true, scope, provider, options, private, consumer) do
    case Session.start(scope,
           owner: self(),
           consumer: consumer,
           provider: provider,
           options: options,
           private: private,
           usage: false
         ) do
      {:ok, session, :starting} -> {:ok, session}
      {:error, _reason} = error -> error
    end
  end

  defp start_prepared(%__MODULE__{} = state, deadline) do
    case Session.start(state.scope,
           owner: self(),
           consumer: nil,
           lease: self(),
           provider: state.provider_module,
           options: state.provider_options,
           private: state.provider_private,
           start_timeout: max(deadline - System.monotonic_time(:millisecond), 1),
           usage: false
         ) do
      {:ok, session, :starting} -> {:ok, %{state | session: session}}
      {:error, _reason} -> {:error, :provider_start_failed}
    end
  end

  def restart_stalled(state) do
    next_index = state.next_turn_index
    closed = close(state)
    closed = %{closed | next_turn_index: next_index, last_provider_sequence: -1}

    case start_replacement(closed) do
      {:ok, replacement} -> {:ok, replacement}
      {:error, reason} -> {:error, reason, closed}
    end
  end

  defp start_replacement(%__MODULE__{} = state) do
    case start_native_session(
           true,
           state.scope,
           state.provider_module,
           state.provider_options,
           state.provider_private,
           self()
         ) do
      {:ok, session} -> {:ok, %{state | session: session}}
      {:error, _reason} = error -> error
    end
  end

  defp active?(%__MODULE__{session: session}), do: session != nil
  defp initial_status(%__MODULE__{}), do: :preparing

  defp supported_channels?(%__MODULE__{media_format: format}, channels),
    do: channels == format.channels

  def acoustic_epoch(state, epoch), do: %{cancel_stall_watch(state) | acoustic_epoch: epoch}

  def acoustic_activity(
        %{
          descriptor: %{speech_start_evidence: :local_acoustic},
          private_allocation: nil,
          pending_policy: nil
        } = state,
        turn,
        kind,
        %{source_epoch: epoch, sequence: sequence, at_ms: at_ms}
      )
      when is_map_key(state.turn_indexes, turn) and is_integer(at_ms) and
             epoch == state.acoustic_epoch and
             is_integer(sequence) and sequence > 0 and
             (state.last_activity == nil or elem(state.last_activity, 0) != state.session or
                sequence > elem(state.last_activity, 1)) do
    state = %{cancel_stall_watch(state) | last_activity: {state.session, sequence}}

    case kind do
      :speech_started ->
        state

      :speech_ended ->
        token = make_ref()
        timer = Process.send_after(self(), {:stt_stall_timeout, token}, at_ms + 4_000, abs: true)

        %{
          state
          | stall_watch: %{
              turn: turn,
              timer: timer,
              token: token,
              at_ms: at_ms,
              session: state.session
            }
        }
    end
  end

  def acoustic_activity(state, _turn, _kind, _at_ms), do: state

  defp cancel_stall_watch(%{stall_watch: nil} = state), do: %{state | reported_stall: nil}

  defp cancel_stall_watch(state) do
    Process.cancel_timer(state.stall_watch.timer)
    %{state | stall_watch: nil, reported_stall: nil}
  end

  defp semantic_signal(state, %Event{kind: :ready} = event) do
    signal = %Signal{
      kind: :connected,
      provider_sequence: event.sequence,
      request_id: event.provider_request_id
    }

    {:ok, signal, %{state | readiness_status: :ready}}
  end

  defp semantic_signal(state, %Event{kind: :speech_started, turn_ref: turn_ref} = event) do
    turn_index = state.next_turn_index

    signal = %Signal{
      kind: :turn_started,
      provider_sequence: event.sequence,
      provider_turn_index: turn_index,
      request_id: event.provider_request_id,
      text: ""
    }

    {:ok, signal,
     %{
       state
       | next_turn_index: turn_index + 1,
         turn_indexes: Map.put(state.turn_indexes, turn_ref, turn_index)
     }}
  end

  defp semantic_signal(state, %Event{kind: :transcript} = event),
    do: turn_signal(state, event, :transcript_updated)

  defp semantic_signal(state, %Event{kind: :turn_resumed} = event),
    do: turn_signal(state, event, :turn_resumed)

  defp semantic_signal(state, %Event{kind: :eager_turn_ended} = event),
    do: turn_signal(state, event, :eager_turn_ended)

  defp semantic_signal(state, %Event{kind: :turn_ended} = event) do
    with {:ok, signal, state} <- turn_signal(state, event, :turn_ended) do
      signal = %{
        signal
        | end_of_turn_confidence: 1.0,
          trigger: endpointing_trigger(event.endpointing)
      }

      state =
        if match?(
             %{turn: turn} when turn == event.turn_ref,
             state.stall_watch || state.reported_stall
           ),
           do: cancel_stall_watch(state),
           else: state

      {:ok, signal, %{state | turn_indexes: Map.delete(state.turn_indexes, event.turn_ref)}}
    end
  end

  defp semantic_signal(_state, _event), do: {:error, :unsupported_event}

  defp turn_signal(state, event, kind) do
    case Map.fetch(state.turn_indexes, event.turn_ref) do
      {:ok, turn_index} ->
        {:ok,
         %Signal{
           kind: kind,
           provider_sequence: event.sequence,
           provider_turn_index: turn_index,
           request_id: event.provider_request_id,
           audio_duration_ms: event.audio_duration_ms,
           text: event.text
         }, state}

      :error ->
        {:error, :unknown_turn}
    end
  end

  defp endpointing_trigger(:inferred_gap), do: "inferred_gap"
  defp endpointing_trigger(:provider_gap), do: "provider_gap"
  defp endpointing_trigger(:local_gap), do: "local_gap"
  defp endpointing_trigger(:provider_semantic), do: "provider_semantic"
end
