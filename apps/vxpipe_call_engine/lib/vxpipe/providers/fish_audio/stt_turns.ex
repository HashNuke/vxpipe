defmodule Vxpipe.Providers.FishAudio.STTTurns do
  @moduledoc false
  defstruct [:request_id, :turn, index: -1, drained?: false]
  def new, do: %__MODULE__{}
  def finished?(state), do: state.drained?

  def advance(%{request_id: nil} = state, %{"type" => "session_started", "request_id" => id})
      when is_binary(id) and byte_size(id) in 1..256 do
    {:ok, %{state | request_id: id},
     {:ready, [readiness: :provider_acknowledged, provider_request_id: id]}}
  end

  def advance(%{request_id: nil}, _), do: {:error, :not_ready}
  def advance(%{drained?: true}, _), do: {:error, :already_drained}

  def advance(%{turn: nil, index: previous} = state, %{
        "type" => "speech_start",
        "turn_index" => index
      })
      when index == previous + 1 do
    turn = make_ref()

    {:ok, %{state | turn: turn, index: index},
     {:speech_started, [turn_ref: turn, provider_request_id: state.request_id]}}
  end

  def advance(%{turn: turn, index: index} = state, %{
        "type" => type,
        "turn_index" => index,
        "text" => text
      })
      when is_reference(turn) and type in ["committed", "draft"] and is_binary(text) and
             byte_size(text) <= 65_536 do
    fields = [turn_ref: turn, text: text, provider_request_id: state.request_id]

    if String.valid?(text) do
      case type do
        "draft" ->
          {:ok, state, {:transcript, fields}}

        "committed" ->
          {:ok, %{state | turn: nil},
           {:turn_ended, [final: true, endpointing: :provider_gap] ++ fields}}
      end
    else
      {:error, :invalid_text}
    end
  end

  def advance(%{index: latest} = state, %{"type" => "committed", "turn_index" => index})
      when is_integer(index) and index >= 0 and index <= latest, do: {:ignore, state}

  def advance(state, %{"type" => "error", "error_type" => "engine_error", "recoverable" => true}),
    do: {:ignore, state}

  def advance(%{turn: nil} = state, %{"type" => "session_done"}),
    do: {:ignore, %{state | drained?: true}}

  def advance(_, _), do: {:error, :invalid_event}
end
