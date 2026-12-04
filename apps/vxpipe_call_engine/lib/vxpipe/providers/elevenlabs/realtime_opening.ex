defmodule Vxpipe.Providers.ElevenLabs.RealtimeOpening do
  @moduledoc false

  alias Vxpipe.Providers.ElevenLabs.Realtime

  def instructions(:generated),
    do: {"Begin the conversation with a brief greeting based on your system instructions.", nil}

  def instructions({:fixed, text}),
    do:
      {"Give the fixed opening now. Speak exactly the following text, with no additions: " <> text,
       text}

  def session_instructions(prompt, nil), do: prompt

  def session_instructions(prompt, greeting) do
    prompt <>
      "\n\nFor the opening response only, say the following text exactly:\n" <>
      greeting <>
      "\nAfter this opening, answer the caller's words according to your role. Do not repeat the opening."
  end

  # Once the old wire generation has ended, retain the room turn, context and
  # output grant. Only a fresh wire response may supply the replacement audio.
  def retry(
        state,
        {:ok, token, %{done?: true, interrupted?: false, opening_retry: :pending} = response}
      ) do
    if state.audio_pending? or state.native_origin != nil or map_size(state.callers) > 0 or
         state.active != nil do
      {:error, :opening_mismatch}
    else
      retry_token = Realtime.token()

      retry = %{
        response
        | id: nil,
          opening_retry: :used,
          audio_sequence: 0,
          done?: false,
          completed?: false,
          settled?: false,
          instructions:
            "Give the fixed opening now. Your entire response must be exactly:\n" <>
              response.fixed
      }

      responses = state.responses |> Map.delete(token) |> Map.put(retry_token, retry)
      :telemetry.execute([:vxpipe, :elevenlabs, :realtime, :opening_retry], %{count: 1}, %{})

      {:retry,
       %{
         state
         | responses: responses,
           retired: Enum.take([response.id | state.retired], 64),
           queue: [retry_token | state.queue]
       }}
    end
  end

  def retry(
        _state,
        {:ok, _token,
         %{done?: true, interrupted?: false, fixed: fixed, text: text, audio_sequence: 0}}
      )
      when is_binary(fixed) and is_binary(text), do: {:error, :missing_opening_audio}

  def retry(state, _response), do: {:ok, state}
end
