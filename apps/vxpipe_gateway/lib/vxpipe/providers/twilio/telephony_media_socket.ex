defmodule Vxpipe.Providers.Twilio.TelephonyMediaSocket do
  @moduledoc false

  @behaviour WebSock

  alias Vxpipe.CallEngine.Telephony.Event
  alias Vxpipe.Gateway.Telephony.TransportReadiness
  alias Vxpipe.Gateway.Telephony.MediaCleanup
  alias Vxpipe.Gateway.Telephony.{MediaBinding, PlaybackMarks, SocketDispatch, SourceEpoch}
  alias Vxpipe.Providers.Twilio.MediaDecoder

  @impl true
  def init(%{binding: %MediaBinding{} = binding, clock: clock} = options)
      when is_function(clock, 0) do
    state = %{
      binding: binding,
      room_monitor: nil,
      cleanup_monitor: nil,
      readiness_resource: TransportReadiness.new(binding),
      clock: clock,
      media_clock: Map.get(options, :media_clock, fn -> System.monotonic_time(:millisecond) end),
      source_epoch: make_ref(),
      source_gate: SourceEpoch.new(),
      leg_monitor: Process.monitor(binding.leg),
      playback_marks: %PlaybackMarks{},
      dispatch: SocketDispatch.new(),
      stream_id: nil
    }

    case Vxpipe.CallEngine.monitor_room(
           binding.tenant_id,
           binding.room_id,
           binding.incarnation_id
         ) do
      {:ok, monitor} -> init_cleanup(%{state | room_monitor: monitor})
      {:error, :room_unavailable} -> {:stop, :room_unavailable, {1008, "room unavailable"}, state}
    end
  end

  @impl true
  def handle_in({message, opcode: :text}, state) do
    case MediaDecoder.decode(decoder_options(state), message) do
      {:ok, {:playback_mark, stream, name}} when stream == state.stream_id ->
        {:ok, %{state | playback_marks: PlaybackMarks.acknowledge(state.playback_marks, name)}}

      {:ok, %Event{kind: :media_started, stream_id: stream_id} = event}
      when is_nil(state.stream_id) ->
        dispatch(event, %{state | stream_id: stream_id})

      {:ok, %Event{kind: :media_started}} ->
        invalid_message(state)

      {:ok, %Event{kind: :media} = event} ->
        dispatch(stamp_media(event, state), state)

      {:ok, %Event{} = event} ->
        dispatch(PlaybackMarks.stamp_dtmf(state.playback_marks, event), state)

      :ignore ->
        {:ok, state}

      {:error, :invalid_twilio_media_message} ->
        invalid_message(state)
    end
  end

  def handle_in({_message, opcode: :binary}, state), do: invalid_message(state)

  @impl true
  def handle_info({:vxpipe_phone_readiness, receiver, reference}, state) do
    :ok = TransportReadiness.reply(state, receiver, reference)
    {:ok, state}
  end

  def handle_info(
        {:vxpipe_playback_command, stream, action, receiver, request},
        %{stream_id: stream} = state
      )
      when is_binary(stream) do
    case PlaybackMarks.command(state.playback_marks, :twilio, stream, action, receiver, request) do
      {:ok, frames, marks} ->
        {:push, frames, %{state | playback_marks: marks}}

      {:error, reason} ->
        send(receiver, {:vxpipe_playback_ack, request, {:error, reason}})
        {:ok, state}
    end
  end

  def handle_info({:vxpipe_playback_command, _stream, _action, receiver, request}, state) do
    send(receiver, {:vxpipe_playback_ack, request, {:error, :wrong_stream}})
    {:ok, state}
  end

  def handle_info(
        {:vxpipe_twilio_socket_send, message},
        %{stream_id: stream_id} = state
      )
      when is_binary(message) and is_binary(stream_id) do
    {:push, {:text, message}, state}
  end

  def handle_info({:vxpipe_sts_source_hold, scope}, state) do
    case SourceEpoch.hold(state.source_epoch, state.source_gate, scope) do
      {:ok, receipt, epoch, gate} ->
        SourceEpoch.reply(scope, :vxpipe_sts_source_hold_ack, {:ok, receipt})
        {:ok, %{state | source_epoch: epoch, source_gate: gate}}

      {:error, reason} ->
        SourceEpoch.reply(scope, :vxpipe_sts_source_hold_ack, {:error, reason})
        {:ok, state}
    end
  end

  def handle_info({:vxpipe_sts_source_arm, scope}, state) do
    case SourceEpoch.arm(state.source_epoch, state.source_gate, scope) do
      {:ok, epoch, gate} ->
        SourceEpoch.reply(scope, :vxpipe_sts_source_arm_ack, {:ok, epoch})
        {:ok, %{state | source_epoch: epoch, source_gate: gate}}

      {:error, reason} ->
        SourceEpoch.reply(scope, :vxpipe_sts_source_arm_ack, {:error, reason})
        {:ok, state}
    end
  end

  def handle_info({:DOWN, monitor, :process, _room, _reason}, %{room_monitor: monitor} = state) do
    {:stop, :normal, {1000, "room ended"}, state}
  end

  def handle_info(
        {:DOWN, monitor, :process, _tracker, _reason},
        %{cleanup_monitor: monitor} = state
      ) do
    {:stop, :normal, {1000, "cleanup unavailable"}, state}
  end

  def handle_info({:DOWN, monitor, :process, leg, _reason}, state)
      when monitor == state.leg_monitor and leg == state.binding.leg do
    {:stop, :normal, {1000, "leg ended"}, state}
  end

  def handle_info(message, state) do
    dispatch_result(SocketDispatch.response(state.dispatch, message), state)
  end

  defp init_cleanup(state) do
    case MediaCleanup.register(state.binding, :telephony_socket) do
      {:ok, nil} -> {:ok, state}
      {:ok, tracker} -> {:ok, %{state | cleanup_monitor: Process.monitor(tracker)}}
      {:error, _reason} -> {:stop, :cleanup_unavailable, {1008, "cleanup unavailable"}, state}
    end
  end

  defp dispatch(event, state) do
    dispatch_result(SocketDispatch.submit(state.dispatch, state.binding.leg, event), state)
  end

  defp stamp_media(%Event{media: media} = event, state) do
    %{
      event
      | media: %{media | received_at: state.media_clock.(), source_epoch: state.source_epoch}
    }
  end

  defp dispatch_result(result, state) do
    case result do
      {:ok, dispatch} -> {:ok, %{state | dispatch: dispatch}}
      # Keep the failure in the close code while allowing orderly local cleanup.
      {:error, _reason} -> {:stop, :normal, {1011, "leg unavailable"}, state}
    end
  end

  defp decoder_options(state) do
    binding = state.binding

    [
      leg_id: binding.client_state_leg_id,
      provider_connection_id: binding.provider_connection_id,
      provider_call_control_id: binding.provider_call_control_id,
      provider_call_leg_id: binding.provider_call_leg_id,
      provider_call_session_id: binding.provider_call_session_id,
      stream_id: state.stream_id,
      received_at: state.clock.()
    ]
  end

  defp invalid_message(state) do
    {:stop, :normal, {1008, "invalid media message"}, state}
  end
end
