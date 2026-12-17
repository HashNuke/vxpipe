defmodule Vxpipe.CallEngine.Capability.SpeechToSpeech.Output do
  @moduledoc """
  Playback settlement for native STS transcripts.

  The capability sends ordered sink requests without blocking on frame delivery.
  The channel retains its single audio credit until delivery settles. Agent
  text always comes from the provider's native transcript events; there is no
  agent-output recognizer.
  """

  alias Vxpipe.CallEngine.Capability.SpeechToSpeech.{
    Failure,
    Opening,
    OutputTranscript,
    ResponseQueue,
    Usage
  }

  alias Vxpipe.CallEngine.Media.{AudioOutputFrame, OutputSink, PCMResampler, PlaybackDownsampler}
  alias Vxpipe.CallEngine.MediaPolicy.Effective
  alias Vxpipe.CallEngine.Speech.{Audio, OutputTurn, Session}
  alias Vxpipe.CallEngine.Telemetry

  defdelegate admit_response(turn_ref, context, sequence, state), to: ResponseQueue
  defdelegate admit_reply(turn_ref, sequence, state), to: ResponseQueue
  defdelegate retire_stale_pending(state), to: ResponseQueue
  defdelegate admit_next_pending(state), to: ResponseQueue

  def handle_audio(%Audio{} = audio, state) do
    case state.active_output do
      %{output: %{ref: ref}} = output when ref == audio.request_ref ->
        with :ok <- Session.validate_audio(state.session, audio),
             true <- audio_route_permitted?(state, state.agent_id, state.human_id),
             {frame, state} = output_frame(output, audio, state) do
          if frame.payload == <<>> do
            case Session.ack_audio(state.session, audio) do
              :ok -> {:noreply, state}
              failure -> stop_audio_failure(:credit, failure, state)
            end
          else
            {request, timer} = OutputSink.request_push(state.sink, frame)

            {:noreply,
             %{state | output_delivery: %{request: request, timer: timer, audio: audio}}}
          end
        else
          false -> discard_denied_audio(audio, state)
          failure -> stop_audio_failure(:validation, failure, state)
        end

      _other ->
        _ = Session.ack_audio(state.session, audio)
        {:noreply, state}
    end
  end

  def check_delivery(message, %{output_delivery: %{request: request}} = state) do
    case :gen_server.check_response(message, request) do
      {:reply, result} -> delivered(result, state)
      {:error, _reason} -> delivered({:error, :sink_unavailable}, state)
      :no_reply -> {:noreply, state}
    end
  end

  def expire_delivery(request, state) do
    case :gen_server.receive_response(request, 0) do
      {:reply, result} -> delivered(result, state)
      :timeout -> delivered({:error, :timeout}, state)
      _unavailable -> delivered({:error, :sink_unavailable}, state)
    end
  end

  def drain_output(%{active_output: %{filter: %PlaybackDownsampler{} = filter} = output} = state) do
    case PlaybackDownsampler.finish(filter) do
      {<<>>, _} ->
        finish_generation(state)

      {pcm, _} ->
        frame = playout_frame(output, pcm, state)
        _ = Vxpipe.CallEngine.Diagnostics.ProbeCapture.filtered_tail(frame)
        {request, timer} = OutputSink.request_push(state.sink, frame)

        {:noreply,
         %{state | output_delivery: %{request: request, timer: timer, tail: output.output.ref}}}
    end
  end

  def drain_output(state), do: finish_generation(state)

  defp finish_generation(state) do
    state = OutputTranscript.acknowledge_generation(state)
    output = state.active_output

    case OutputSink.finish(state.sink, output.sink_turn, self()) do
      :ok ->
        OutputTranscript.generated(state)

      {:error, _reason} = failure ->
        stop_audio_failure(:finish, failure, state)
    end
  end

  defp delivered(result, %{output_delivery: %{tail: ref, timer: timer}} = state) do
    Process.cancel_timer(timer)
    state = %{state | output_delivery: nil}

    cond do
      not match?(%{output: %{ref: ^ref}}, state.active_output) -> {:noreply, state}
      result == :ok -> finish_generation(state)
      true -> stop_audio_failure(:push, result, state)
    end
  end

  defp delivered(result, %{output_delivery: %{audio: audio, timer: timer}} = state) do
    Process.cancel_timer(timer)
    state = %{state | output_delivery: nil}

    reference = audio.request_ref
    active? = match?(%{output: %{ref: ^reference}}, state.active_output)

    if active? and result != :ok do
      stop_audio_failure(:push, result, state)
    else
      # Interruption may release a blocked push with an error. A fenced
      # output still retires its exact credit without publishing audio or text.
      case Session.ack_audio(state.session, audio) do
        :ok -> {:noreply, state}
        failure -> stop_audio_failure(:credit, failure, state)
      end
    end
  end

  defp discard_denied_audio(audio, state) do
    case Session.ack_audio(state.session, audio) do
      :ok ->
        {_played, state} = fence_output(state)
        {:noreply, state}

      failure ->
        stop_audio_failure(:credit, failure, state)
    end
  end

  def complete_playback(turn, played_ms, state) do
    case state.active_output do
      %{sink_turn: ^turn} = output ->
        state = %{state | active_output: %{output | playback_done?: true, played_ms: played_ms}}
        maybe_finish_turn(state)

      _other ->
        {:noreply, state}
    end
  end

  def maybe_finish_turn(%{active_output: nil} = state), do: {:noreply, state}

  def maybe_finish_turn(%{active_output: output} = state) do
    if output.generation_done? and output.playback_done? and output_text_ready?(output, state) do
      played_ms = output.played_ms

      case Session.settle_output(
             state.session,
             output.output,
             provider_playback_ms(state, output, played_ms)
           ) do
        :ok ->
          state = publish_agent_transcript(output, played_ms, state)
          _ = emit_turn_usage(state, output.provider_turn, :succeeded, played_ms)

          state =
            state
            |> Opening.completed(output.provider_turn)
            |> Map.merge(%{active_output: nil, egress_ms: played_ms})

          send(
            state.owner,
            {:vxpipe_sts_turn_completed, self(), state.agent_id, output.provider_turn,
             output.owner_sequence}
          )

          Vxpipe.CallEngine.Capability.SpeechToSpeech.DataOutput.settled(state, output, played_ms)
          admit_next_pending(state)

        {:error, _reason} ->
          stop_unavailable(:provider_failed, state)
      end
    else
      {:noreply, state}
    end
  end

  defp output_text_ready?(output, state),
    do: Opening.audio_only?(state) or OutputTranscript.ready?(output)

  defp publish_agent_transcript(output, played_ms, state) do
    text = OutputTranscript.text(output, played_ms)

    cond do
      is_nil(text) ->
        state

      played_ms <= 0 ->
        send(
          state.owner,
          {:vxpipe_sts_interrupted, self(), state.agent_id, output.provider_turn, 0, :no_prefix,
           output.owner_sequence}
        )

        state

      transcript_route_permitted?(state, state.agent_id, state.human_id) ->
        send(
          state.owner,
          {:vxpipe_sts_agent_transcript, self(), state.agent_id, text, output.provider_turn,
           played_ms, output.transcript_interval, output.owner_sequence}
        )

        state

      true ->
        state
    end
  end

  defp drain_queue(state) do
    case admit_next_pending(state) do
      {:noreply, state} -> state
    end
  end

  def settle_fenced_output(state, event) do
    handle = %OutputTurn{session: state.session, turn_ref: event.turn_ref, ref: event.request_ref}

    case Session.settle_output(state.session, handle, 0) do
      :ok -> :ok
      {:error, _reason} -> :ok
    end
  end

  defp settle_fenced_generation(_state, %{generation_done?: false}, _played_ms), do: :ok

  defp settle_fenced_generation(state, %{output: handle} = output, played_ms) do
    case Session.settle_output(
           state.session,
           handle,
           provider_playback_ms(state, output, played_ms)
         ) do
      :ok -> :ok
      {:error, _reason} -> :ok
    end
  end

  defp provider_playback_ms(state, output, played_ms) do
    format = state.descriptor.format
    samples_per_second = format.sample_rate * format.channels
    source_milliseconds = output.input_samples * 1_000
    source_ms = div(source_milliseconds, samples_per_second)
    packet_units = samples_per_second * 20
    padded_ms = div(source_milliseconds + packet_units - 1, packet_units) * 20
    # Native sinks may pad the final packet with silence. Physical completion
    # still fences the turn; padding is not generated provider PCM.
    if played_ms <= padded_ms, do: min(played_ms, source_ms), else: played_ms
  end

  # A reversible hold always stops local playback. Providers without a wire
  # cancellation command can finish generating into the fenced credit path.
  def request_interrupt?(:hold, %{descriptor: %{output_on_hold: :drain}}), do: false
  def request_interrupt?(:provider_reported, _state), do: false
  def request_interrupt?(_source, _state), do: true

  def fence_output(state), do: fence_output(state, :request_interrupt)

  def fence_output(state, source)
      when source in [:request_interrupt, :provider_reported, :hold] do
    case state.active_output do
      nil ->
        {0, state}

      %{sink_turn: turn, provider_turn: provider_turn} = output ->
        played_ms =
          case OutputSink.interrupt(state.sink, turn, self()) do
            {:ok, played} -> played
            {:error, _reason} -> 0
          end

        _ = clear_sink(state)

        cond do
          request_interrupt?(source, state) -> interrupt_provider(state, provider_turn)
          source == :hold -> drain_provider(state, provider_turn)
          true -> :ok
        end

        _ = settle_fenced_generation(state, output, played_ms)
        _ = emit_turn_usage(state, provider_turn, :cancelled, played_ms)
        state = cancel_text_deadline(state)

        prefix = interrupted_prefix(output, played_ms)

        send(
          state.owner,
          {:vxpipe_sts_interrupted, self(), state.agent_id, provider_turn, played_ms, prefix,
           output.owner_sequence}
        )

        # A fenced opening (hold, policy revocation, provider interruption) has ended; keeping
        # its gate would discard caller input for the rest of the call.
        state = Opening.completed(state, provider_turn)

        {played_ms,
         drain_queue(%{
           state
           | active_output: nil,
             fenced_turns: MapSet.put(state.fenced_turns, provider_turn)
         })}
    end
  end

  defp cancel_text_deadline(%{active_output: %{text_deadline: nil}} = state), do: state

  defp cancel_text_deadline(%{active_output: %{text_deadline: timer}} = state) do
    _ = Process.cancel_timer(timer)
    %{state | active_output: %{state.active_output | text_deadline: nil}}
  end

  defp interrupted_prefix(_output, played_ms) when played_ms <= 0, do: :no_prefix

  defp interrupted_prefix(output, played_ms) do
    text = OutputTranscript.text(output, played_ms)

    cond do
      is_nil(text) ->
        :no_prefix

      OutputTranscript.aligned?(output) ->
        {:aligned_prefix, text, output.transcript_interval}

      true ->
        {:unverified_prefix, text}
    end
  end

  defp emit_turn_usage(state, provider_turn, outcome, egress_ms) do
    case state.usage_context do
      nil ->
        :ok

      context ->
        descriptor = state.descriptor || %{}

        observations =
          Usage.turn_observations(context, descriptor, provider_turn, outcome, egress_ms)

        unless observations == [] do
          send(state.owner, {:vxpipe_usage_observations, self(), observations})
        end

        :ok
    end
  end

  defp clear_sink(state) do
    case OutputSink.clear(state.sink) do
      {:ok, _dropped} -> :ok
      {:error, _reason} -> :ok
    end
  end

  defp drain_provider(state, turn_ref) do
    case Session.provider(state.session) do
      provider when is_pid(provider) -> send(provider, {:vxpipe_speech_output_drain, turn_ref})
      _unavailable -> :ok
    end
  end

  def interrupt_provider(state, turn_ref) do
    provider = Session.provider(state.session)

    if is_pid(provider) do
      try do
        apply(state.provider, :interrupt, [provider, turn_ref])
      catch
        _, _ -> :ok
      end
    end

    :ok
  end

  def audio_route_permitted?(%{policy: nil}, _source, _recipient), do: true

  def audio_route_permitted?(%{policy: policy}, source, recipient),
    do: Effective.audio_route_permitted?(policy, source, recipient)

  def transcript_route_permitted?(%{policy: nil}, _source, _recipient), do: true

  def transcript_route_permitted?(%{policy: policy}, source, recipient),
    do: Effective.transcript_route_permitted?(policy, source, recipient)

  defp output_frame(output, %Audio{payload: payload} = audio, state) do
    {pcm, filter} =
      if state.descriptor.format.sample_rate == 24_000 and state.room_format.sample_rate == 16_000 do
        {pcm, _, filter} =
          PlaybackDownsampler.push(output.filter || PlaybackDownsampler.new(), payload)

        {pcm, filter}
      else
        {pcm, _} =
          PCMResampler.resample(
            payload,
            output.input_samples,
            state.descriptor.format.sample_rate,
            state.room_format.sample_rate
          )

        {pcm, nil}
      end

    updated = %{
      output
      | input_samples: output.input_samples + div(byte_size(audio.payload), 2),
        filter: filter
    }

    frame = playout_frame(output, pcm, state)

    _ =
      Vxpipe.CallEngine.Diagnostics.ProbeCapture.reply(
        frame,
        payload,
        state.descriptor.format.sample_rate
      )

    {frame, %{state | active_output: updated}}
  end

  defp playout_frame(output, payload, state) do
    format = state.descriptor.format
    identity = state.frame_identity

    struct!(AudioOutputFrame, %{
      tenant_id: Map.get(identity, :tenant_id, "tenant"),
      room_id: Map.get(identity, :room_id, "room"),
      incarnation_id: Map.get(identity, :incarnation_id, "incarnation"),
      participant_id: state.agent_id,
      connection_id: Map.get(identity, :connection_id, "connection"),
      command_id: Map.get(identity, :command_id, "command"),
      correlation_id: output.sink_turn,
      codec: format.encoding,
      sample_rate: state.room_format.sample_rate,
      channels: format.channels,
      byte_order: format.byte_order,
      payload: payload,
      audio_scope: :conversation,
      origin: :participant,
      output_generation: state.output_generation,
      reply_to: self()
    })
  end

  def stop_audio_failure(stage, result, state) do
    reason =
      case result do
        {:error, reason} -> reason
        _unexpected -> :unknown
      end

    Failure.report(stage, reason)
    stop_unavailable(:audio_output_failed, state)
  end

  def stop_unavailable(reason, state) do
    Telemetry.provider_failure(:sts, state.provider, reason)

    case state.active_output do
      %{provider_turn: turn, played_ms: played} ->
        _ = emit_turn_usage(state, turn, :failed, played)

      _no_active ->
        :ok
    end

    send(state.owner, {:vxpipe_sts_unavailable, self(), reason})
    {:stop, reason, state}
  end
end
