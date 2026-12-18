defmodule Vxpipe.Gateway.WebRTC.AudioEgress do
  @moduledoc false

  use GenServer

  @behaviour Vxpipe.CallEngine.Readiness.Adapter

  alias ExRTP.Packet
  alias Vxpipe.CallEngine.Media.AudioOutputFrame
  alias Vxpipe.CallEngine.Readiness.Resource
  alias Vxpipe.CallEngine.Recording.EgressHandoff
  alias Vxpipe.Gateway.AudioQuality.Playout
  alias Vxpipe.Gateway.Media.EgressAcceptance
  alias Vxpipe.Gateway.WebRTC.{EncodedAudioFrame, OpusEncoder}

  alias Vxpipe.CallEngine.Media.RoomFormat
  @frame_duration_ms 20
  @rtp_timestamp_step 960

  def start_link(options), do: GenServer.start_link(__MODULE__, options)

  @impl true
  def readiness(output) do
    GenServer.call(output, :readiness, 1_000)
  catch
    :exit, _reason -> {:error, :unavailable}
  end

  @doc false
  def recording_binding(output) do
    GenServer.call(output, :recording_binding, 1_000)
  catch
    :exit, _reason -> {:error, :unavailable}
  end

  def child_spec(options) do
    %{
      id: {__MODULE__, Keyword.fetch!(options, :connection_id)},
      start: {__MODULE__, :start_link, [options]},
      restart: :temporary
    }
  end

  @impl true
  def init(options) do
    {encoder_module, encoder_options} = Keyword.get(options, :encoder, {OpusEncoder, []})

    format = RoomFormat.from_options(options)

    case encoder_module.new(Keyword.put(encoder_options, :sample_rate, format.sample_rate)) do
      {:ok, encoder} ->
        {:ok,
         %{
           connection_id: Keyword.fetch!(options, :connection_id),
           current: nil,
           playout: Playout.new(options),
           room_format: format,
           frame_bytes: format.frame_samples * 2,
           encoder: encoder,
           encoder_module: encoder_module,
           readiness_resource:
             Resource.new(
               :audio_output,
               {:participant, Keyword.fetch!(options, :participant_id)},
               __MODULE__,
               options,
               binding: Keyword.fetch!(options, :connection_id)
             ),
           maximum_packets: Keyword.get(options, :maximum_packets, 500),
           pace_ref: nil,
           pending_finish: nil,
           pending_clear: nil,
           pending_push: nil,
           peer_connection: Keyword.fetch!(options, :peer_connection),
           progress_interval_packets: Keyword.get(options, :progress_interval_packets, 5),
           queue: :queue.new(),
           recording_egress: nil,
           remainder: <<>>,
           rtp_sequence: 0,
           rtp_timestamp: 0,
           schedule: Keyword.get(options, :schedule, &Process.send_after/3),
           send_rtp: Keyword.get(options, :send_rtp, &send_rtp/3),
           ssrc: :rand.uniform(4_294_967_295),
           track_id: Keyword.fetch!(options, :track_id)
         }}

      {:error, _reason} ->
        {:stop, :encoder_unavailable}
    end
  end

  @impl true
  def handle_call(:readiness, _from, state) do
    status = if state.track_id != nil and is_pid(state.peer_connection), do: :ready, else: :failed
    {:reply, {:ok, state.readiness_resource, status}, state}
  end

  def handle_call(:recording_binding, _from, %{recording_egress: nil} = state),
    do: {:reply, {:error, :recording_not_bound}, state}

  def handle_call(:recording_binding, _from, state),
    do:
      {:reply, {:ok, state.readiness_resource, state.recording_egress, state.room_format}, state}

  def handle_call(
        {:vxpipe_audio_output, %AudioOutputFrame{} = frame},
        from,
        %{pending_push: nil, pending_clear: nil} = state
      ) do
    with :ok <- validate_frame(frame, state),
         {:ok, state} <- establish_turn(frame, state) do
      pcm = state.remainder <> frame.payload
      state = %{state | remainder: <<>>}

      case buffer_available_pcm(pcm, state) do
        {:accepted, state} ->
          reply_after_maybe_send(state)

        {:backpressure, pending_pcm, state} ->
          case maybe_send(state) do
            {:ok, state} ->
              {:noreply, %{state | pending_push: %{from: from, pcm: pending_pcm}}}

            {:error, reason} ->
              {:reply, {:error, reason}, state}
          end

        {:error, reason, state} ->
          {:reply, {:error, reason}, state}
      end
    else
      {:error, reason} -> {:reply, {:error, reason}, state}
    end
  end

  def handle_call(
        {:vxpipe_bind_recording_egress, %EgressHandoff{} = handoff},
        _from,
        %{current: nil, recording_egress: nil} = state
      ) do
    {:reply, :ok, %{state | recording_egress: handoff}}
  end

  def handle_call({:vxpipe_bind_recording_egress, %EgressHandoff{}}, _from, state) do
    {:reply, {:error, :recording_already_bound}, state}
  end

  def handle_call(
        :vxpipe_audio_output_drain,
        _from,
        %{current: nil, pace_ref: nil, pending_clear: nil} = state
      ),
      do: {:reply, :ok, state}

  def handle_call(:vxpipe_audio_output_drain, _from, state),
    do: {:reply, {:error, :output_not_drained}, state}

  def handle_call(:vxpipe_audio_output_clear, from, %{pending_clear: nil} = state) do
    state = state |> reply_to_pending_calls() |> discard_queued()

    if is_nil(state.pace_ref) do
      {played, state} = complete_clear(state)
      {:reply, {:ok, played}, state}
    else
      {:noreply, %{state | pending_clear: from}}
    end
  end

  def handle_call(:vxpipe_audio_output_clear, _from, state),
    do: {:reply, {:error, :clearing}, state}

  def handle_call({:vxpipe_audio_output, %AudioOutputFrame{}}, _from, state) do
    {:reply, {:error, :busy}, state}
  end

  def handle_call(
        {:vxpipe_audio_output_finish, turn, callback},
        from,
        %{pending_finish: nil, pending_clear: nil} = state
      ) do
    with :ok <- validate_finish(turn, callback, state) do
      case prepare_finish(state) do
        {:ok, state} ->
          case maybe_send_or_complete(state) do
            {:ok, state} -> {:reply, :ok, state}
            {:error, reason} -> {:reply, {:error, reason}, state}
          end

        {:backpressure, state} ->
          {:noreply, %{state | pending_finish: %{from: from}}}

        {:error, reason, state} ->
          {:reply, {:error, reason}, state}
      end
    else
      {:error, reason} -> {:reply, {:error, reason}, state}
    end
  end

  def handle_call({:vxpipe_audio_output_finish, _turn, _callback}, _from, state) do
    {:reply, {:error, :busy}, state}
  end

  def handle_call(
        {:vxpipe_audio_output_interrupt, _turn, _callback},
        _from,
        %{pending_clear: pending} = state
      )
      when not is_nil(pending) do
    {:reply, {:error, :clearing}, state}
  end

  def handle_call({:vxpipe_audio_output_interrupt, turn, callback}, _from, state) do
    case validate_interrupt(turn, callback, state) do
      :ok ->
        played_ms = state.current.played_packets * @frame_duration_ms

        state =
          state
          |> reply_to_pending_calls()
          |> Map.merge(%{
            current: nil,
            playout: Playout.reset(state.playout),
            pace_ref: nil,
            pending_finish: nil,
            pending_push: nil,
            queue: :queue.new(),
            remainder: <<>>
          })

        {:reply, {:ok, played_ms}, state}

      {:error, reason} ->
        {:reply, {:error, reason}, state}
    end
  end

  @impl true
  def handle_info(
        {:vxpipe_audio_pace, pace_ref},
        %{pace_ref: pace_ref, pending_clear: from} = state
      )
      when not is_nil(from) do
    {played, state} = state |> advance_playout() |> complete_clear()
    GenServer.reply(from, {:ok, played})
    {:noreply, state}
  end

  def handle_info({:vxpipe_audio_pace, pace_ref}, %{pace_ref: pace_ref} = state) do
    state = state |> Map.put(:pace_ref, nil) |> advance_playout()

    with {:ok, state} <- drain_pending_push(state),
         {:ok, state} <- drain_pending_finish(state),
         state <- maybe_notify_progress(state, false),
         {:ok, state} <- maybe_send_or_complete(state) do
      {:noreply, state}
    else
      {:error, reason, state} -> {:stop, reason, state}
      {:error, reason} -> {:stop, reason, state}
    end
  end

  def handle_info(:vxpipe_audio_quality_renegotiated, state),
    do: {:noreply, %{state | playout: Playout.renegotiate(state.playout)}}

  def handle_info(_message, state), do: {:noreply, state}

  defp validate_frame(frame, state) do
    cond do
      frame.connection_id != state.connection_id ->
        {:error, :wrong_connection}

      frame.codec != :linear16 ->
        {:error, :unsupported_audio}

      frame.sample_rate != state.room_format.sample_rate ->
        {:error, :unsupported_audio}

      frame.channels != 1 ->
        {:error, :unsupported_audio}

      frame.byte_order != :little ->
        {:error, :unsupported_audio}

      frame.audio_scope not in [:conversation, :private, :mixed] ->
        {:error, :invalid_frame}

      Map.get(frame, :origin, :participant) not in [:participant, :room] ->
        {:error, :invalid_frame}

      not is_pid(frame.reply_to) ->
        {:error, :invalid_frame}

      not is_binary(frame.payload) or byte_size(frame.payload) == 0 ->
        {:error, :invalid_frame}

      true ->
        :ok
    end
  end

  defp establish_turn(frame, %{current: nil} = state) do
    current = %{
      callback: frame.reply_to,
      audio_scope: frame.audio_scope,
      origin: Map.get(frame, :origin, :participant),
      command_id: frame.command_id,
      correlation_id: frame.correlation_id,
      incarnation_id: frame.incarnation_id,
      room_id: frame.room_id,
      source_participant_id: frame.participant_id,
      sample_rate: frame.sample_rate,
      channels: frame.channels,
      tenant_id: frame.tenant_id,
      finished: false,
      last_progress_packets: 0,
      packet_count: 0,
      played_packets: 0,
      started: false
    }

    {:ok, %{state | current: current}}
  end

  defp establish_turn(frame, state) do
    current = state.current

    if current.audio_scope == frame.audio_scope and
         Map.get(current, :origin, :participant) ==
           Map.get(frame, :origin, :participant) and
         current.correlation_id == frame.correlation_id and
         current.command_id == frame.command_id and
         current.callback == frame.reply_to and current.tenant_id == frame.tenant_id and
         current.room_id == frame.room_id and current.incarnation_id == frame.incarnation_id and
         current.source_participant_id == frame.participant_id and not current.finished do
      {:ok, state}
    else
      {:error, :busy}
    end
  end

  defp buffer_available_pcm(pcm, state) do
    frame_count = div(byte_size(pcm), state.frame_bytes)
    available = max(state.maximum_packets - :queue.len(state.queue), 0)
    accepted_count = min(frame_count, available)
    accepted_bytes = accepted_count * state.frame_bytes
    <<accepted::binary-size(^accepted_bytes), pending::binary>> = pcm

    frame_bytes = state.frame_bytes
    frames = for <<frame::binary-size(^frame_bytes) <- accepted>>, do: frame

    case encode_frames(frames, state) do
      {:ok, packets} ->
        state = enqueue_packets(packets, state)

        if div(byte_size(pending), state.frame_bytes) == 0 do
          {:accepted, %{state | remainder: pending}}
        else
          {:backpressure, pending, state}
        end

      {:error, reason} ->
        {:error, reason, state}
    end
  end

  defp encode_frames(frames, state) do
    Enum.reduce_while(frames, {:ok, []}, fn frame, {:ok, packets} ->
      case state.encoder_module.encode(state.encoder, frame) do
        {:ok, payload} ->
          {:cont, {:ok, [%EncodedAudioFrame{payload: payload, pcm: frame} | packets]}}

        {:error, _reason} ->
          {:halt, {:error, :encode_failed}}
      end
    end)
    |> case do
      {:ok, packets} -> {:ok, Enum.reverse(packets)}
      {:error, _reason} = error -> error
    end
  end

  defp enqueue_packets(packets, state) do
    queue = Enum.reduce(packets, state.queue, &:queue.in/2)
    current = %{state.current | packet_count: state.current.packet_count + length(packets)}
    %{state | current: current, queue: queue}
  end

  defp validate_finish(turn, callback, %{current: current}) when current != nil do
    if current.correlation_id == turn and current.callback == callback and not current.finished do
      :ok
    else
      {:error, :wrong_turn}
    end
  end

  defp validate_finish(_turn, _callback, _state), do: {:error, :wrong_turn}

  defp validate_interrupt(turn, callback, %{current: current}) when current != nil do
    if current.correlation_id == turn and current.callback == callback do
      :ok
    else
      {:error, :wrong_turn}
    end
  end

  defp validate_interrupt(_turn, _callback, _state), do: {:error, :wrong_turn}

  defp reply_to_pending_calls(state) do
    if state.pending_push != nil do
      GenServer.reply(state.pending_push.from, {:error, :interrupted})
    end

    if state.pending_finish != nil do
      GenServer.reply(state.pending_finish.from, {:error, :interrupted})
    end

    state
  end

  defp discard_queued(state) do
    %{state | queue: :queue.new(), remainder: <<>>, pending_push: nil, pending_finish: nil}
  end

  defp complete_clear(state) do
    played = if state.current, do: state.current.played_packets * @frame_duration_ms, else: 0

    {played,
     %{
       state
       | current: nil,
         playout: Playout.reset(state.playout),
         pending_clear: nil,
         pace_ref: nil
     }}
  end

  defp enqueue_final_remainder(%{remainder: <<>>} = state), do: {:ok, state}

  defp enqueue_final_remainder(state) do
    if :queue.len(state.queue) >= state.maximum_packets do
      {:error, :queue_full}
    else
      padding_bytes = state.frame_bytes - byte_size(state.remainder)
      pcm = state.remainder <> :binary.copy(<<0>>, padding_bytes)

      case state.encoder_module.encode(state.encoder, pcm) do
        {:ok, payload} ->
          current = %{state.current | packet_count: state.current.packet_count + 1}
          frame = %EncodedAudioFrame{payload: payload, pcm: pcm}

          {:ok,
           %{
             state
             | current: current,
               queue: :queue.in(frame, state.queue),
               remainder: <<>>
           }}

        {:error, _reason} ->
          {:error, :encode_failed}
      end
    end
  end

  defp maybe_send(%{pace_ref: nil} = state), do: send_next(state)
  defp maybe_send(state), do: {:ok, state}

  defp maybe_send_or_complete(state) do
    cond do
      state.pace_ref != nil ->
        {:ok, state}

      not :queue.is_empty(state.queue) ->
        send_next(state)

      state.current != nil and state.current.finished ->
        {:ok, complete_turn(state)}

      state.current != nil and state.current.started ->
        {:ok, %{state | playout: Playout.empty(state.playout)}}

      true ->
        {:ok, state}
    end
  end

  defp send_next(state) do
    case :queue.out(state.queue) do
      {{:value, %EncodedAudioFrame{} = frame}, queue} ->
        packet =
          Packet.new(frame.payload,
            payload_type: 111,
            sequence_number: state.rtp_sequence,
            timestamp: state.rtp_timestamp,
            ssrc: state.ssrc,
            marker: not state.current.started
          )

        case state.send_rtp.(state.peer_connection, state.track_id, packet) do
          :ok ->
            :ok =
              EgressAcceptance.record(
                state.recording_egress,
                state.current,
                state.connection_id,
                frame.pcm
              )

            _ =
              Vxpipe.CallEngine.Diagnostics.ProbeCapture.egress(
                state.current,
                state.connection_id,
                frame.pcm,
                packet
              )

            state = maybe_notify_started(state)
            pace_ref = make_ref()
            _timer = state.schedule.(self(), {:vxpipe_audio_pace, pace_ref}, @frame_duration_ms)

            {:ok,
             %{
               state
               | pace_ref: pace_ref,
                 playout: Playout.frame(state.playout, state.current),
                 queue: queue,
                 rtp_sequence: rem(state.rtp_sequence + 1, 65_536),
                 rtp_timestamp: rem(state.rtp_timestamp + @rtp_timestamp_step, 4_294_967_296)
             }}

          {:error, _reason} ->
            {:error, :rtp_unavailable}
        end

      {:empty, _queue} ->
        {:ok, state}
    end
  end

  defp maybe_notify_started(%{current: %{started: false} = current} = state) do
    send(
      current.callback,
      {:vxpipe_audio_playback, self(), current.correlation_id, :started}
    )

    %{state | current: %{current | started: true}}
  end

  defp maybe_notify_started(state), do: state

  defp advance_playout(%{current: %{started: true} = current} = state) do
    %{state | current: %{current | played_packets: current.played_packets + 1}}
  end

  defp advance_playout(state), do: state

  defp maybe_notify_progress(
         %{current: %{finished: true, started: true} = current} = state,
         force?
       ) do
    progress_due? =
      current.played_packets > current.last_progress_packets and
        current.played_packets < current.packet_count and
        (force? or
           current.played_packets - current.last_progress_packets >=
             state.progress_interval_packets)

    if progress_due? do
      send(
        current.callback,
        {:vxpipe_audio_playback, self(), current.correlation_id,
         {:progress, current.played_packets * @frame_duration_ms,
          current.packet_count * @frame_duration_ms}}
      )

      %{state | current: %{current | last_progress_packets: current.played_packets}}
    else
      state
    end
  end

  defp maybe_notify_progress(state, _force?), do: state

  defp drain_pending_push(%{pending_push: nil} = state), do: {:ok, state}

  defp drain_pending_push(%{pending_push: pending} = state) do
    state = %{state | pending_push: nil}

    case buffer_available_pcm(pending.pcm, state) do
      {:accepted, state} ->
        GenServer.reply(pending.from, :ok)
        {:ok, state}

      {:backpressure, pending_pcm, state} ->
        {:ok, %{state | pending_push: %{pending | pcm: pending_pcm}}}

      {:error, reason, state} ->
        GenServer.reply(pending.from, {:error, reason})
        {:error, reason, state}
    end
  end

  defp reply_after_maybe_send(state) do
    case maybe_send(state) do
      {:ok, state} -> {:reply, :ok, state}
      {:error, reason} -> {:reply, {:error, reason}, state}
    end
  end

  defp prepare_finish(state) do
    case enqueue_final_remainder(state) do
      {:ok, state} ->
        state = state |> put_in([:current, :finished], true) |> maybe_notify_progress(true)
        {:ok, state}

      {:error, :queue_full} ->
        {:backpressure, state}

      {:error, reason} ->
        {:error, reason, state}
    end
  end

  defp drain_pending_finish(%{pending_finish: nil} = state), do: {:ok, state}

  defp drain_pending_finish(%{pending_finish: pending} = state) do
    state = %{state | pending_finish: nil}

    case prepare_finish(state) do
      {:ok, state} ->
        GenServer.reply(pending.from, :ok)
        {:ok, state}

      {:backpressure, state} ->
        {:ok, %{state | pending_finish: pending}}

      {:error, reason, state} ->
        GenServer.reply(pending.from, {:error, reason})
        {:error, reason, state}
    end
  end

  defp complete_turn(state) do
    current = state.current

    send(
      current.callback,
      {:vxpipe_audio_playback, self(), current.correlation_id,
       {:completed, current.played_packets * @frame_duration_ms}}
    )

    %{state | current: nil, playout: Playout.reset(state.playout), remainder: <<>>}
  end

  defp send_rtp(peer_connection, track_id, packet) do
    ExWebRTC.PeerConnection.send_rtp(peer_connection, track_id, packet)
  end
end
