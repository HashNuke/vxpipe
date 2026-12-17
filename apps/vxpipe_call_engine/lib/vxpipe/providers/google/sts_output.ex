defmodule Vxpipe.Providers.Google.STSOutput do
  @moduledoc "Google STS bounded output assembly and completion through engine output credit."

  alias Vxpipe.CallEngine.Speech.{Channel, Event}

  @maximum_pending_audio 16
  @maximum_text_bytes 65_536

  def buffer_transcript(
        %{audio_fenced?: false, output: %{interrupted?: true, turn_ref: old}, input_turn: turn} =
          state,
        text
      )
      when is_reference(turn) and turn != old do
    accumulated = (state.output_text || "") <> text

    if byte_size(accumulated) <= @maximum_text_bytes,
      do: {:ok, %{state | output_text: accumulated}},
      else: {:error, :session_failed}
  end

  def buffer_transcript(%{audio_fenced?: true} = state, _text), do: {:ok, state}
  def buffer_transcript(%{generation_pending_done?: true} = state, _text), do: {:ok, state}

  def buffer_transcript(%{output: %{generation_done?: true}} = state, _text),
    do: {:ok, state}

  def buffer_transcript(state, text) do
    accumulated = (state.output_text || "") <> text

    if byte_size(accumulated) <= @maximum_text_bytes,
      do: publish_transcript(%{state | output_text: accumulated}),
      else: {:error, :session_failed}
  end

  def publish_transcript(%{output: nil} = state), do: {:ok, state}
  def publish_transcript(%{output_text: nil} = state), do: {:ok, state}

  def publish_transcript(state) do
    case Event.emit(state.channel, :output_transcript,
           turn_ref: state.output.turn_ref,
           text: state.output_text
         ) do
      result when result in [:ok, :discarded] -> {:ok, state}
      _failure -> {:error, :session_failed}
    end
  end

  def buffer_audio(state, pcm) do
    case state.output do
      %{interrupted?: true, turn_ref: old}
      when is_reference(state.input_turn) and state.input_turn != old ->
        buffer_pending_audio(state, pcm)

      %{queue: queue} = output when length(queue) < @maximum_pending_audio ->
        {:ok, %{state | output: %{output | queue: queue ++ [pcm]}}}

      %{queue: _full} ->
        {:error, :session_failed}

      nil ->
        buffer_pending_audio(state, pcm)
    end
  end

  defp buffer_pending_audio(state, pcm) do
    if length(state.audio_buffer) < @maximum_pending_audio do
      {:ok, %{state | audio_buffer: state.audio_buffer ++ [pcm]}}
    else
      {:error, :session_failed}
    end
  end

  def open_output(state, turn_ref, output_ref) do
    %{
      state
      | output: %{
          turn_ref: turn_ref,
          output_ref: output_ref,
          queue: state.audio_buffer,
          awaiting: nil,
          generation_done?: state.generation_pending_done?,
          interrupted?: false,
          completed_emitted?: false
        },
        audio_buffer: [],
        generation_pending_done?: false
    }
  end

  def current_legacy_turn?(%{input_turn: turn}, turn) when is_reference(turn), do: true
  def current_legacy_turn?(%{output: %{turn_ref: turn}}, turn) when is_reference(turn), do: true
  def current_legacy_turn?(_state, _turn), do: false

  # Only the model currently producing untagged media may enter drain. A
  # retained playback slot can outlive its model and overlap a newer reply.
  def drain_held(%{response_start?: true, responses: %{wire: turn}} = state, turn),
    do: %{state | draining_turn: turn}

  def drain_held(
        %{response_start?: false, output: %{turn_ref: turn}, model_turn_complete?: false} = state,
        turn
      ),
      do: %{state | draining_turn: turn, output_text: nil}

  def drain_held(state, _turn), do: state

  # Gemini can report interrupted and turnComplete together. Finish handling
  # all events owned by the held model before clearing its wire identity.
  def ordered_events(%{draining_turn: nil}, events), do: events

  def ordered_events(_state, events) do
    {ends, rest} = Enum.split_with(events, &match?({:turn_complete, _}, &1))
    rest ++ ends
  end

  def route_event(%{draining_turn: turn}, {kind, _})
      when not is_nil(turn) and kind in [:audio, :output_transcript], do: :discard

  # Legacy input_turn can already refer to the restored caller. An interruption
  # closes only the old output, and a duplicate end cannot finish the new grant.
  def route_event(%{response_start?: false, draining_turn: turn, output: output}, event)
      when not is_nil(turn) and event in [:generation_complete, :interrupted] do
    case output do
      %{turn_ref: ^turn, generation_done?: false} -> :finish_drain
      _other -> :discard
    end
  end

  def route_event(state, {:turn_complete, _}), do: {:deliver, %{state | draining_turn: nil}}
  def route_event(%{draining_turn: turn}, :interrupted) when not is_nil(turn), do: :finish_drain
  def route_event(state, _event), do: {:deliver, state}

  def settle_output(%{input_turn: turn} = state, turn),
    do: %{
      state
      | output: nil,
        output_text: nil,
        input_turn: nil,
        input_text: nil,
        input_ended?: false
    }

  def settle_output(state, _turn), do: %{state | output: nil}

  def mark_generation_done(%{audio_fenced?: true} = state), do: state

  def mark_generation_done(%{output: nil} = state),
    do: %{state | generation_pending_done?: true}

  def mark_generation_done(
        %{output: %{interrupted?: true, turn_ref: old}, input_turn: turn} = state
      )
      when is_reference(turn) and turn != old,
      do: %{state | generation_pending_done?: true}

  def mark_generation_done(state),
    do: %{state | output: %{state.output | generation_done?: true}}

  def drain_output(
        %{output: %{queue: [], awaiting: nil, generation_done?: true} = output} = state
      ) do
    case Event.emit(state.channel, :output_completed,
           turn_ref: output.turn_ref,
           request_ref: output.output_ref
         ) do
      :ok -> {:ok, %{state | output: %{output | awaiting: :completed, completed_emitted?: true}}}
      _failure -> {:error, :session_failed}
    end
  end

  def drain_output(%{output: %{interrupted?: true}} = state), do: {:ok, state}

  def drain_output(%{output: %{queue: [pcm | rest], awaiting: nil} = output} = state) do
    case Channel.submit(state.channel, output.output_ref, pcm) do
      {:ok, credit} ->
        {:ok, %{state | output: %{output | queue: rest, awaiting: credit}}}

      _failure ->
        {:error, :session_failed}
    end
  end

  def drain_output(state), do: {:ok, state}
end
