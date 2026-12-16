defmodule Vxpipe.Providers.ElevenLabs.RealtimeInput do
  @moduledoc "Orders live audio, explicit caller text and private continuations around server VAD."
  alias Vxpipe.Providers.ElevenLabs.Realtime

  def audio(state, context, pcm) do
    with true <- not explicit_waiting?(state) and not queued_input?(state),
         {:ok, message} <- Realtime.audio(pcm),
         :ok <- state.wire_module.send_control(state.wire, message) do
      state = %{
        state
        | context: context,
          audio_pending?: true,
          audio_serial: state.audio_serial + 1
      }

      if quiet?(pcm) do
        {:reply, :ok, state}
      else
        now = System.monotonic_time(:millisecond)

        started =
          if state.signal_at && now - state.signal_at < 1_000,
            do: state.signal_started_at,
            else: now

        {:reply, :ok,
         %{state | signal_serial: state.audio_serial, signal_at: now, signal_started_at: started}}
      end
    else
      false -> {:reply, {:error, :busy}, state}
      {:error, :invalid_audio} -> {:reply, {:error, :invalid_audio}, state}
      _failure -> {:stop, {:shutdown, :session_failed}, {:error, :session_failed}, state}
    end
  end

  def accept_input?(:text, state), do: not state.audio_pending? and map_size(state.responses) < 16

  # Allow server VAD to classify buffered signal before resuming. Digital
  # silence does not keep a reply waiting. An actual onset gates the entire
  # utterance until both its endpoint and final transcript have arrived.
  def accept_input?(:platform_event, state) do
    now = System.monotonic_time(:millisecond)

    quiet? =
      is_nil(state.signal_at) or elapsed?(now - state.signal_at, now - state.signal_started_at)

    quiet? and map_size(state.responses) == 0 and map_size(state.tools) == 0
  end

  # This guard is only for signal with no VAD onset. Continuous background
  # noise must not hold the conversation indefinitely.
  @doc false
  def elapsed?(gap, window), do: gap >= 1_000 or window >= 3_000

  # About -50 dBFS peak. Continuous low-level telephony comfort noise
  # must not extend the guard indefinitely. Server speech events still win.
  defp quiet?(<<>>), do: true

  defp quiet?(<<sample::little-signed-16, rest::binary>>) when sample in -103..103,
    do: quiet?(rest)

  defp quiet?(_), do: false

  defp explicit_waiting?(%{active: nil}), do: false
  defp explicit_waiting?(state), do: is_nil(Map.fetch!(state.responses, state.active).id)

  defp queued_input?(state),
    do: Enum.any?(state.queue, &(not Map.fetch!(state.responses, &1).continuation?))
end
