defmodule Vxpipe.CallEngine.Capability.SpeechToSpeech do
  @moduledoc """
  Agent-owned speech-to-speech capability.

  Runs in a temporary tree under the agent's `ParticipantCapabilitySupervisor`.
  It owns the STS allocation and forwards policy-checked evidence to the room
  authority, which remains the only transcript publisher.
  """

  use GenServer

  @behaviour Vxpipe.CallEngine.Readiness.Adapter

  alias Vxpipe.CallEngine.MediaPolicy.Snapshot
  alias Vxpipe.CallEngine.Readiness.Resource
  alias Vxpipe.CallEngine.Speech.{Audio, Event, Session}

  import Vxpipe.CallEngine.Capability.SpeechToSpeech.Output,
    only: [
      admit_reply: 3,
      admit_response: 4,
      handle_audio: 2,
      complete_playback: 3,
      admit_next_pending: 1,
      fence_output: 1,
      fence_output: 2,
      drain_output: 1,
      settle_fenced_output: 2,
      stop_unavailable: 2,
      audio_route_permitted?: 3
    ]

  alias Vxpipe.CallEngine.Telemetry

  alias Vxpipe.CallEngine.Capability.SpeechToSpeech.{
    CallerEvents,
    DataEvents,
    Failure,
    HistoryBarrier,
    Hold,
    Input,
    Opening,
    OutputTranscript,
    Policy,
    ResponseOrigins,
    ToolEvents,
    Usage
  }

  @call_timeout 5_000

  def start_link(options) do
    GenServer.start_link(__MODULE__, options, Keyword.take(options, [:name]))
  end

  def child_spec(options) do
    %{
      id: {__MODULE__, Keyword.fetch!(options, :agent_id)},
      start: {__MODULE__, :start_link, [options]},
      restart: :temporary
    }
  end

  @impl Vxpipe.CallEngine.Readiness.Adapter
  defdelegate readiness(capability), to: Vxpipe.CallEngine.Capability.SpeechToSpeech.Readiness

  @spec push_audio(pid(), String.t(), binary()) ::
          :ok | {:error, :source_mismatch | :policy_denied | :held | :not_ready | term()}
  def push_audio(capability, source_id, pcm) when is_pid(capability) do
    GenServer.call(capability, {:push_audio, source_id, pcm}, @call_timeout)
  catch
    :exit, _reason -> {:error, :unavailable}
  end

  def input_format(capability), do: GenServer.call(capability, :input_format, @call_timeout)

  def bind_input(capability, ingress),
    do: GenServer.call(capability, {:bind_input, ingress}, @call_timeout)

  def transfer_denied(capability) do
    send(capability, {:vxpipe_transfer_denied, self()})
  end

  @spec push_text(pid(), String.t()) :: :ok | {:error, term()}
  def push_text(capability, text) when is_pid(capability) and is_binary(text) do
    GenServer.call(capability, {:push_text, text}, @call_timeout)
  catch
    :exit, _reason -> {:error, :unavailable}
  end

  @spec input_activity(pid(), :started | :ended) :: :ok | {:error, term()}
  def input_activity(capability, boundary) when is_pid(capability) do
    GenServer.call(capability, {:input_activity, boundary}, @call_timeout)
  catch
    :exit, _reason -> {:error, :unavailable}
  end

  @spec begin_opening(pid(), Vxpipe.CallEngine.Speech.Opening.t()) :: :ok | {:error, term()}
  def begin_opening(capability, opening) do
    GenServer.call(capability, {:begin_opening, opening}, @call_timeout)
  catch
    :exit, _reason -> {:error, :unavailable}
  end

  @spec interrupt(pid()) :: {:ok, non_neg_integer()} | {:error, term()}
  def interrupt(capability) when is_pid(capability) do
    GenServer.call(capability, :interrupt, @call_timeout)
  catch
    :exit, _reason -> {:error, :unavailable}
  end

  @spec hold(pid()) :: :ok | {:error, term()}
  def hold(capability) when is_pid(capability) do
    GenServer.call(capability, :hold, @call_timeout)
  catch
    :exit, _reason -> {:error, :unavailable}
  end

  @spec apply_policy(pid(), term()) :: :ok | {:error, term()}
  def apply_policy(capability, policy) when is_pid(capability) do
    GenServer.call(capability, {:apply_policy, policy}, @call_timeout)
  catch
    :exit, _reason -> {:error, :unavailable}
  end

  @spec release(pid()) :: :ok | {:error, term()}
  @spec release(pid(), reference()) :: :ok | {:error, term()}
  def release(capability, epoch \\ make_ref()) when is_pid(capability) and is_reference(epoch) do
    GenServer.call(capability, {:release, epoch}, @call_timeout)
  catch
    :exit, _reason -> {:error, :unavailable}
  end

  @spec release(pid(), reference(), non_neg_integer()) :: :ok | {:error, term()}
  def release(capability, epoch, generation)
      when is_pid(capability) and is_reference(epoch) and is_integer(generation) and
             generation >= 0 do
    GenServer.call(capability, {:release, epoch, generation}, @call_timeout)
  catch
    :exit, _reason -> {:error, :unavailable}
  end

  def admit_tool(capability, call, mode),
    do: GenServer.call(capability, {:admit_tool, call, mode}, @call_timeout)

  def finish_tool(capability, call),
    do: GenServer.call(capability, {:finish_tool, call}, @call_timeout)

  @spec send_tool_result(pid(), reference(), term()) :: :ok | {:error, term()}
  def send_tool_result(capability, call_ref, result)
      when is_pid(capability) and is_reference(call_ref) do
    GenServer.call(capability, {:send_tool_result, call_ref, result}, @call_timeout)
  catch
    :exit, _reason -> {:error, :unavailable}
  end

  @impl true
  def init(options) do
    case OutputTranscript.timeout_ms(options) do
      {:ok, timeout} -> init_session(Keyword.put(options, :output_transcript_timeout_ms, timeout))
      {:error, reason} -> {:stop, reason}
    end
  end

  defp init_session(options) do
    owner = Keyword.fetch!(options, :owner)
    {provider, provider_options} = Keyword.fetch!(options, :provider)
    scope = Keyword.fetch!(options, :speech_scope)

    session_options = [
      owner: self(),
      consumer: self(),
      provider: provider,
      options: provider_options,
      private: Keyword.get(options, :provider_private, []),
      usage: false
    ]

    case Session.start(scope, session_options) do
      {:ok, session, :starting} ->
        state = %{
          owner: owner,
          owner_monitor: Process.monitor(owner),
          room_history_barrier?: Keyword.get(options, :room_history_barrier?, false),
          pending_reseed_barrier: nil,
          agent_id: Keyword.fetch!(options, :agent_id),
          activation_id: Keyword.get(options, :activation_id),
          data_events: %{},
          data_wait_id: nil,
          data_retry_id: nil,
          reply_only?: false,
          denial_window?: false,
          data_output_sequence: nil,
          suppressed_activity: nil,
          human_id: Keyword.fetch!(options, :human_id),
          provider: provider,
          session: session,
          descriptor: nil,
          opening_started?: false,
          opening_playing?: Keyword.get(options, :opening_pending?, false),
          opening_turn: nil,
          fixed_opening?: false,
          sink: Keyword.fetch!(options, :sink),
          output_delivery: nil,
          policy: Keyword.get(options, :policy),
          policy_revision: Keyword.get(options, :policy_revision, 0),
          caller_source: Keyword.get(options, :caller_source, :sts),
          frame_identity: Keyword.get(options, :frame_identity, %{}),
          room_format: Vxpipe.CallEngine.Media.RoomFormat.from_options(options),
          usage_context:
            Usage.normalize_context(
              Keyword.get(options, :usage_context),
              Keyword.get(options, :frame_identity, %{})
            ),
          readiness: :preparing,
          remote_mcp_owner: Keyword.get(options, :remote_mcp_owner),
          readiness_resource:
            Resource.new(
              :speech_to_speech,
              {:participant, Keyword.fetch!(options, :agent_id)},
              __MODULE__,
              Keyword.fetch!(options, :provider)
            ),
          held?: Keyword.get(options, :input_required?, false),
          input_required?: Keyword.get(options, :input_required?, false),
          private_destination?: Keyword.get(options, :private_destination?, false),
          input: nil,
          input_monitor: nil,
          input_epoch: nil,
          input_policy: nil,
          origin_policy_revision: 0,
          input_contract: nil,
          input_sequence: nil,
          input_turns: MapSet.new(),
          origin_lifecycle_revision: make_ref(),
          response_origins: ResponseOrigins.new(),
          external_activity_origin: nil,
          activity_admission: :idle,
          pending_turns: [],
          tool_turns: MapSet.new(),
          tool_calls: %{},
          fenced_turns: MapSet.new(),
          caller_turns: %{},
          active_output: nil,
          output_generation: Keyword.get(options, :output_generation, 0),
          egress_ms: 0,
          dropped_ingress_chunks: 0,
          output_transcript_timeout_ms: Keyword.fetch!(options, :output_transcript_timeout_ms)
        }

        {:ok, state}

      {:error, _reason} ->
        Telemetry.provider_failure(:sts, provider, :provider_failed)
        {:stop, :provider_start_failed}
    end
  end

  @impl true
  def handle_call({:data_input, activation, id, call}, {owner, _}, state)
      when is_binary(id) or is_nil(id) do
    if is_nil(call) or ToolEvents.current?(state, call),
      do: DataEvents.claim(state, owner, activation, id),
      else: {:reply, false, state}
  end

  def handle_call(:input_format, _from, state), do: {:reply, Input.format(state), state}

  def handle_call({:bind_input, ingress}, {owner, _tag}, state) when is_pid(ingress),
    do: Input.bind(state, ingress, owner)

  def handle_call(:readiness_binding, _from, state) do
    {:reply, {:ok, state.readiness_resource, state.readiness, state.remote_mcp_owner}, state}
  end

  def handle_call({:push_audio, _source, _pcm}, _from, %{held?: true} = state) do
    {:reply, {:error, :held}, state}
  end

  def handle_call({:push_audio, _source, _pcm}, _from, %{input_required?: true} = state),
    do: {:reply, {:error, :framed_input_required}, state}

  def handle_call({:push_audio, source, pcm}, _from, state) do
    cond do
      source != state.human_id ->
        {:reply, {:error, :source_mismatch}, state}

      not audio_route_permitted?(state, state.human_id, state.agent_id) ->
        {:reply, {:error, :policy_denied}, state}

      true ->
        {result, state} = Input.submit_audio(state, pcm)
        {:reply, result, state}
    end
  end

  def handle_call({:begin_opening, opening}, {caller, _tag}, state),
    do: Opening.start(opening, caller, state)

  def handle_call({:push_text, _text}, _from, %{held?: true} = state) do
    {:reply, {:error, :held}, state}
  end

  def handle_call({:push_text, text}, _from, state) do
    {result, state} = Input.submit_text(state, text)

    case result do
      {:ok, _handle} -> {:reply, :ok, state}
      :ok -> {:reply, :ok, state}
      {:error, _reason} = error -> {:reply, error, state}
    end
  end

  def handle_call({:input_activity, _boundary}, _from, %{input: ingress} = state)
      when is_pid(ingress),
      do: {:reply, {:error, :input_owned_by_ingress}, state}

  def handle_call({:input_activity, boundary}, _from, state) do
    {result, state} = Input.submit_activity(state, boundary)
    {:reply, result, state}
  end

  def handle_call(:interrupt, _from, state) do
    {played_ms, state} = fence_output(state)
    {:reply, {:ok, played_ms}, state}
  end

  def handle_call(:hold, _from, state), do: Hold.hold(state)

  def handle_call({:release, epoch}, _from, state) when is_reference(epoch),
    do: Hold.release(state, epoch)

  def handle_call({:release, epoch, generation}, {owner, _tag}, %{owner: owner} = state)
      when is_reference(epoch) and is_integer(generation) and
             generation >= state.output_generation do
    Hold.release(%{state | output_generation: generation}, epoch)
  end

  def handle_call({:release, _epoch, _generation}, _from, state),
    do: {:reply, {:error, :invalid_release}, state}

  def handle_call({:apply_policy, policy}, _from, state), do: Policy.apply_direct(state, policy)

  def handle_call({:vxpipe_apply_media_policy, %Snapshot{} = snapshot}, _from, state) do
    Policy.apply(state, snapshot)
  end

  def handle_call({:vxpipe_apply_media_policy, _invalid}, _from, state) do
    {:reply, {:error, :invalid_policy}, state}
  end

  def handle_call({:admit_tool, call, mode}, {owner, _tag}, state),
    do: ToolEvents.admit(state, call, mode, owner)

  def handle_call({:finish_tool, call}, {owner, _tag}, state),
    do: ToolEvents.finish(state, call, owner)

  def handle_call({:send_tool_result, call, result}, {owner, _tag}, state),
    do: ToolEvents.deliver_result(state, call, result, owner)

  @impl true
  def handle_info({:vxpipe_transfer_denied, owner}, %{owner: owner, denial_window?: true} = state) do
    state = %{state | denial_window?: false}

    if DataEvents.idle?(state) do
      {result, state} = ResponseOrigins.submit(state, {:platform_event, :transfer_denied})
      accepted? = result == :ok or match?({:ok, _}, result)
      {:noreply, %{state | reply_only?: ToolEvents.restrict_reply?(state.reply_only?, accepted?)}}
    else
      {:noreply, state}
    end
  end

  def handle_info({:vxpipe_transfer_denied, _}, state), do: {:noreply, state}

  def handle_info(
        {:vxpipe_speech, %Event{session: session, kind: :ready} = event},
        %{session: session} = state
      ) do
    with :ok <- Session.ack(session, event),
         {:ok, descriptor} <- Session.describe(session) do
      case validate_transcript_mode(descriptor, state) do
        :ok ->
          send(state.owner, {:vxpipe_sts_ready, self()})
          {:noreply, %{state | descriptor: descriptor, readiness: :ready}}

        {:error, reason} ->
          stop_unavailable(reason, state)
      end
    else
      _failure -> stop_unavailable(:provider_failed, state)
    end
  end

  def handle_info({:vxpipe_speech, %Event{session: session} = event}, %{session: session} = state) do
    handle_event(event, state)
  end

  def handle_info(
        {:vxpipe_speech_audio, %Audio{session: session} = audio},
        %{session: session} = state
      ) do
    handle_audio(audio, state)
  end

  def handle_info(
        {:output_push_timeout, request},
        %{output_delivery: %{request: request}} = state
      ),
      do: Vxpipe.CallEngine.Capability.SpeechToSpeech.Output.expire_delivery(request, state)

  def handle_info({:vxpipe_speech_audio, %Audio{}}, state) do
    {:noreply, state}
  end

  def handle_info(
        {:vxpipe_data_wait_gate, owner, activation, id, phase},
        %{owner: owner, activation_id: activation} = state
      )
      when is_binary(id) do
    {:noreply, %{state | data_wait_id: DataEvents.gate(state.data_wait_id, id, phase)}}
  end

  def handle_info(
        {:vxpipe_wait_activity, owner, epoch, ref, :started},
        %{owner: owner, input_epoch: epoch, data_wait_id: id} = state
      )
      when is_binary(id) and is_reference(epoch) and is_reference(ref),
      do: {:noreply, %{state | activity_admission: :suppressed, suppressed_activity: ref}}

  def handle_info(
        {:vxpipe_wait_activity, owner, epoch, ref, :ended},
        %{owner: owner, input_epoch: epoch, suppressed_activity: ref} = state
      )
      when is_reference(ref),
      do: {:noreply, %{state | activity_admission: :idle, suppressed_activity: nil}}

  def handle_info({:vxpipe_data_dispatch, owner, entry}, %{owner: owner} = state),
    do: DataEvents.dispatch(entry, state)

  def handle_info(
        {:vxpipe_retry_expired, owner, id, {turn, sequence}},
        %{
          owner: owner,
          data_retry_id: id,
          active_output: %{provider_turn: turn, owner_sequence: sequence}
        } = state
      )
      when is_binary(id) do
    {_played, next} = fence_output(state)
    {:noreply, %{next | data_retry_id: nil}}
  end

  def handle_info({:vxpipe_retry_done, owner, id}, %{owner: owner, data_retry_id: id} = state),
    do: {:noreply, %{state | data_retry_id: nil}}

  def handle_info({:vxpipe_retry_expired, _, _, _}, state), do: {:noreply, state}
  def handle_info({:vxpipe_retry_done, _, _}, state), do: {:noreply, state}

  def handle_info({:vxpipe_sts_published_history, owner, entry}, state),
    do: HistoryBarrier.published(state, owner, entry)

  def handle_info({:vxpipe_sts_reseed_history_barrier, channel, provider, reference}, state),
    do: HistoryBarrier.channel(state, channel, provider, reference)

  def handle_info({:vxpipe_sts_reseed_room_ready, owner, reference}, state),
    do: HistoryBarrier.room(state, owner, reference)

  def handle_info({:vxpipe_sts_input, ingress, reference, frame, revision, epoch}, state),
    do: Input.deliver(state, ingress, reference, frame, revision, epoch)

  def handle_info(
        {:vxpipe_sts_activity, ingress, reference, boundary, intervals, epoch},
        state
      ) do
    {result, state} =
      case Input.validate_activity(state, ingress, boundary, intervals, epoch) do
        :ok -> Input.submit_activity(state, boundary)
        error -> {error, state}
      end

    if is_pid(ingress) and ingress == state.input,
      do:
        send(
          ingress,
          {:vxpipe_sts_activity_result, self(), reference, Input.activity_ack(state, result)}
        )

    {:noreply, state}
  end

  def handle_info({:DOWN, monitor, :process, _input, _reason}, %{input_monitor: monitor} = state),
    do: stop_unavailable(:input_unavailable, state)

  def handle_info(
        {:vxpipe_speech_closed, session, reason},
        %{session: session, descriptor: %{continuity: :history_reseed}} = state
      )
      when reason in [:reseed_failed, :moderation] do
    Failure.report(:session_closed, reason)
    stop_unavailable(reason, state)
  end

  def handle_info({:vxpipe_speech_closed, session, reason}, %{session: session} = state) do
    Failure.report(:session_closed, reason)
    stop_unavailable(:provider_failed, state)
  end

  def handle_info(
        {:vxpipe_audio_playback, sink, turn, {:completed, played_ms}},
        %{sink: sink} = state
      ) do
    complete_playback(turn, played_ms, state)
  end

  def handle_info({:vxpipe_audio_playback, _sink, _turn, _progress}, state) do
    {:noreply, state}
  end

  def handle_info({:vxpipe_output_transcript_timeout, output_ref}, state),
    do: OutputTranscript.expire(output_ref, state)

  def handle_info({:DOWN, monitor, :process, _owner, _reason}, %{owner_monitor: monitor} = state) do
    {:stop, :shutdown, state}
  end

  def handle_info(message, %{output_delivery: %{}} = state),
    do: Vxpipe.CallEngine.Capability.SpeechToSpeech.Output.check_delivery(message, state)

  def handle_info({:data_output, probe, quiet?, delay}, state) do
    Vxpipe.CallEngine.Capability.SpeechToSpeech.DataOutput.check(state, probe, quiet?, delay)
    {:noreply, state}
  end

  def handle_info(_message, state), do: {:noreply, state}

  @impl true
  def terminate(_reason, state) do
    _ = Session.close(state.session)
    :ok
  end

  @impl true
  def format_status(status) do
    status
    |> Map.put(:state, :speech_to_speech_capability)
    |> Map.put(:message, :redacted)
    |> Map.update(:reason, :redacted, &reportable_reason/1)
    |> Map.put(:log, [])
  end

  # Only locally defined failure codes are safe to include in a crash report.
  defp reportable_reason(reason)
       when reason in [
              :audio_output_failed,
              :input_cutover,
              :input_unavailable,
              :invalid_provider_message,
              :missing_output_transcript,
              :moderation,
              :output_text_overflow,
              :output_transcript_missing,
              :output_transcript_timeout,
              :pending_caller_overflow,
              :pending_tool_overflow,
              :pending_turn_overflow,
              :provider_failed,
              :reseed_failed,
              :stale_tool_origin,
              :tool_not_permitted,
              :unsafe_hold
            ],
       do: reason

  defp reportable_reason(_reason), do: :redacted

  defp handle_event(%Event{kind: :speech_started} = event, state) do
    with :ok <- Session.ack(state.session, event),
         {:ok, state} <- Input.track_turn(state, event.turn_ref),
         {:ok, state} <- CallerEvents.forward(state, event) do
      state =
        if state.held?, do: state, else: %{state | reply_only?: false, denial_window?: false}

      send(
        state.owner,
        {:vxpipe_sts_speech_started, self(), state.agent_id, event.turn_ref}
      )

      case state.active_output do
        nil ->
          {:noreply, state}

        _active when is_map(state.descriptor) and state.descriptor.barge_in == :provider ->
          # The provider owns barge-in: caller onset opens the caller turn but
          # leaves output playing. The provider yields if it chooses to.
          {:noreply, state}

        _active ->
          {_played, state} = fence_output(state)
          {:noreply, state}
      end
    else
      {:error, :pending_caller_overflow} -> stop_unavailable(:pending_caller_overflow, state)
      _failure -> stop_unavailable(:provider_failed, state)
    end
  end

  defp handle_event(%Event{kind: :input_transcript} = event, state) do
    with :ok <- Session.ack(state.session, event),
         {:ok, state} <- CallerEvents.forward(state, event) do
      {:noreply, state}
    else
      _failure -> stop_unavailable(:provider_failed, state)
    end
  end

  defp handle_event(%Event{kind: :turn_ended} = event, state) do
    with :ok <- Session.ack(state.session, event),
         {:ok, state} <- CallerEvents.forward(state, event) do
      state = %{state | input_turns: MapSet.delete(state.input_turns, event.turn_ref)}

      cond do
        MapSet.member?(state.tool_turns, event.turn_ref) ->
          {:noreply, state}

        state.descriptor.response_start? ->
          admit_next_pending(state)

        state.held? ->
          {:noreply, state}

        true ->
          admit_reply(event.turn_ref, event.sequence, state)
      end
    else
      _failure -> stop_unavailable(:provider_failed, state)
    end
  end

  defp handle_event(%Event{kind: kind} = event, state)
       when kind in [:opening_started, :platform_started, :tool_reply_started] do
    case Session.ack(state.session, event) do
      :ok -> admit_reply(event.turn_ref, event.sequence, state)
      {:error, _reason} -> stop_unavailable(:provider_failed, state)
    end
  end

  defp handle_event(%Event{kind: :response_started} = event, state) do
    case Session.ack(state.session, event) do
      :ok -> admit_response(event.turn_ref, event.response_context, event.sequence, state)
      {:error, _reason} -> stop_unavailable(:provider_failed, state)
    end
  end

  defp handle_event(%Event{kind: :output_transcript} = event, state) do
    with :ok <- Session.ack(state.session, event) do
      OutputTranscript.accept(event, state)
    else
      _failure -> stop_unavailable(:provider_failed, state)
    end
  end

  defp handle_event(%Event{kind: :output_completed} = event, state) do
    with :ok <- Session.ack(state.session, event) do
      case state.active_output do
        %{output: %{ref: ref}} when ref == event.request_ref ->
          drain_output(state)

        _fenced ->
          # Fence-terminal marker for an already-fenced turn: release the
          # channel slot with zero egress, publish nothing, then admit any
          # queued turn whose policy still allows it.
          _ = settle_fenced_output(state, event)
          admit_next_pending(state)
      end
    else
      _failure -> stop_unavailable(:provider_failed, state)
    end
  end

  defp handle_event(%Event{kind: :interrupted} = event, state) do
    with :ok <- Session.ack(state.session, event) do
      if MapSet.member?(state.fenced_turns, event.turn_ref) do
        {:noreply, %{state | fenced_turns: MapSet.delete(state.fenced_turns, event.turn_ref)}}
      else
        case state.active_output do
          %{provider_turn: turn} when turn == event.turn_ref ->
            {_played, state} = fence_output(state, :provider_reported)
            {:noreply, state}

          _other ->
            send(
              state.owner,
              {:vxpipe_sts_interrupted, self(), state.agent_id, event.turn_ref, 0, :no_prefix,
               event.sequence}
            )

            {:noreply, state}
        end
      end
    else
      _failure -> stop_unavailable(:provider_failed, state)
    end
  end

  defp handle_event(%Event{kind: :input_submitted} = event, state) do
    case Session.ack(state.session, event) do
      :ok -> {:noreply, state}
      {:error, _reason} -> stop_unavailable(:provider_failed, state)
    end
  end

  defp handle_event(%Event{kind: :provider_usage} = event, state) do
    case Session.ack(state.session, event) do
      :ok ->
        observations =
          Vxpipe.CallEngine.Capability.SpeechToSpeech.ProviderUsage.observations(
            state.usage_context,
            state.descriptor,
            event.usage
          )

        unless observations == [] do
          send(state.owner, {:vxpipe_usage_observations, self(), observations})
        end

        {:noreply, state}

      _failure ->
        stop_unavailable(:provider_failed, state)
    end
  end

  defp handle_event(%Event{kind: kind} = event, state)
       when kind in [:tool_call, :tool_cancelled] do
    with :ok <- Session.ack(state.session, event),
         {:ok, state} <- ToolEvents.forward(state, event) do
      {:noreply, state}
    else
      {:error, :pending_tool_overflow} -> stop_unavailable(:pending_tool_overflow, state)
      {:error, :stale_tool_origin} -> stop_unavailable(:stale_tool_origin, state)
      {:error, :tool_not_permitted} -> stop_unavailable(:tool_not_permitted, state)
      _failure -> stop_unavailable(:provider_failed, state)
    end
  end

  defp handle_event(_event, state), do: stop_unavailable(:invalid_provider_message, state)

  defp validate_transcript_mode(%{output_transcript?: true}, _state), do: :ok

  defp validate_transcript_mode(_descriptor, _state), do: {:error, :missing_output_transcript}
end
