defmodule Vxpipe.Providers.Soniox.STTTurns do
  @moduledoc false
  @derive {Inspect, only: [:turn]}
  defstruct [:turn, committed: ""]

  def new, do: %__MODULE__{}

  def advance(state, tokens) when is_list(tokens) do
    consume(tokens, state, "", [], false)
  end

  def advance(_, _), do: {:error, :invalid_message}

  defp consume([], state, provisional, events, changed?) do
    events =
      if changed?,
        do: [{:transcript, [turn_ref: state.turn, text: state.committed <> provisional]} | events],
        else: events

    {:ok, state, Enum.reverse(events)}
  end

  defp consume([%{"text" => "<end>", "is_final" => true} | rest], state, _, events, _) do
    events =
      if state.turn,
        do: [
          {:turn_ended,
           [turn_ref: state.turn, text: state.committed, endpointing: :provider_semantic]}
          | events
        ],
        else: events

    consume(rest, new(), "", events, false)
  end

  defp consume([%{"text" => marker, "is_final" => flag} | rest], state, suffix, events, changed?)
       when marker in ["<end>", "<fin>", ""] and is_boolean(flag),
       do: consume(rest, state, suffix, events, changed?)

  defp consume([%{"text" => text, "is_final" => final} | rest], state, suffix, events, _)
       when is_binary(text) and is_boolean(final) and
              byte_size(text) + byte_size(state.committed) + byte_size(suffix) <= 65_536 do
    {state, events} = start_turn(state, events)

    if final do
      consume(rest, %{state | committed: state.committed <> text}, suffix, events, true)
    else
      consume(rest, state, suffix <> text, events, true)
    end
  end

  defp consume(_, _, _, _, _), do: {:error, :invalid_message}

  defp start_turn(%{turn: nil} = state, events) do
    turn = make_ref()
    {%{state | turn: turn}, [{:speech_started, [turn_ref: turn]} | events]}
  end

  defp start_turn(state, events), do: {state, events}
end
