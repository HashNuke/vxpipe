defmodule Vxpipe.Providers.AssemblyAI.STTTurns do
  @moduledoc false
  defstruct [:session_id, :turn, :order, last_final: -1]

  def new, do: %__MODULE__{}
  def finished?(state), do: is_nil(state.turn)

  def decode(state, payload) when is_binary(payload) and byte_size(payload) <= 262_144 do
    with {:ok, frame} <- JSON.decode(payload), do: advance(state, frame)
  end

  def decode(_, _), do: :error

  defp advance(%{session_id: nil} = state, %{"type" => "Begin", "id" => id})
       when is_binary(id) and byte_size(id) in 1..256 do
    {:ok, %{state | session_id: id},
     {:ready, [readiness: :provider_acknowledged, provider_request_id: id]}}
  end

  defp advance(%{session_id: nil}, _), do: :error
  defp advance(state, %{"type" => "Termination"}), do: {:ok, state, :terminated}

  defp advance(%{turn: nil} = state, %{"type" => "SpeechStarted"}) do
    state = %{state | turn: make_ref()}
    {:ok, state, {:speech_started, identity(state)}}
  end

  defp advance(state, %{
         "type" => "Turn",
         "turn_order" => order,
         "end_of_turn" => final,
         "transcript" => text
       })
       when is_integer(order) and order >= 0 and is_boolean(final) and is_binary(text) and
              byte_size(text) <= 65_536 do
    cond do
      order <= state.last_final ->
        {:ok, state, :ignore}

      final and text == "" and is_nil(state.turn) ->
        {:ok, %{state | last_final: order}, :ignore}

      is_nil(state.turn) or state.order not in [nil, order] ->
        :error

      final ->
        {:ok, %{state | turn: nil, order: nil, last_final: order},
         {:turn_ended, identity(state) ++ [text: text, endpointing: :provider_semantic]}}

      true ->
        {:ok, %{state | order: order}, {:transcript, identity(state) ++ [text: text]}}
    end
  end

  defp advance(_, _), do: :error
  defp identity(state), do: [turn_ref: state.turn, provider_request_id: state.session_id]
end
