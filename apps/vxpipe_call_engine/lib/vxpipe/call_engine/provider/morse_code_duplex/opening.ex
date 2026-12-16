defmodule Vxpipe.CallEngine.Provider.MorseCodeDuplex.Opening do
  @moduledoc "Queues engine-owned Morse replies without a caller turn or reply prefix."

  alias Vxpipe.CallEngine.Provider.MorseCode.Encoder
  alias Vxpipe.CallEngine.Provider.MorseCodeDuplex.{Output, ReplyFlow}
  alias Vxpipe.CallEngine.Speech.{Event, Opening}
  alias Vxpipe.CallEngine.Speech.Duplex.{BurstResponses, TurnInference}

  def platform_event(state, context, reference, event) do
    if state.decoder.started? or state.pending_tools != %{} or
         TurnInference.status(state.inference) != :idle do
      {:reply, {:error, :busy}, state}
    else
      text = Vxpipe.CallEngine.Speech.PlatformEvent.local_reply(event)
      start(state, context, reference, {:fixed, text})
    end
  end

  def start(state, context, reference, request) do
    with true <- not state.held? and Output.idle?(state.timeline) and state.segments == %{},
         true <- Opening.valid?(request),
         text = text(request),
         {:ok, pcm} <- Encoder.encode(state.config, text),
         {:ok, next} <- ReplyFlow.enqueue(state, %{text: text, pcm: pcm, context: context}),
         :ok <-
           Event.emit(state.channel, :input_submitted,
             request_ref: reference,
             provenance: :locally_measured
           ) do
      {bursts, []} = BurstResponses.input_accepted(next.bursts, context)
      {:reply, :ok, %{next | bursts: bursts, unanswered?: true}}
    else
      false -> {:reply, {:error, :busy}, state}
      _failure -> {:stop, {:shutdown, :session_failed}, {:error, :session_failed}, state}
    end
  end

  defp text(:generated), do: "HELLO"
  defp text({:fixed, text}), do: text
end
