defmodule Vxpipe.CallEngine.RoomAuthority.NativeCue do
  @moduledoc """
  Correlates a native announcement with the accepted tool call and one
  later output. The capability orders its acceptance marker before any
  replies to that result and reports prior queued output separately.
  """
  alias Vxpipe.CallEngine.RoomAuthority.DataPlayback

  @grace_ms 5_000
  defstruct [:pid, :call, :until, :after_sequence, :turn]

  def arm(state, wait) do
    cue =
      Enum.find_value(state.sts_tool_calls, fn {call, pending} ->
        if pending.tool_call_id == wait.tool_call_id and pending.name == "data_request",
          do: %__MODULE__{pid: state.speech_to_speech_capability.pid, call: call, until: grace()}
      end)

    %{wait | cue: cue}
  end

  def accepted(
        %{
          data_wait: %{
            id: id,
            activation_id: activation,
            cue: %__MODULE__{pid: pid, call: call, after_sequence: nil} = cue
          },
          speech_to_speech_capability: %{pid: pid, activation_id: activation}
        } = state,
        pid,
        id,
        call,
        sequence
      )
      when is_integer(sequence) and sequence >= 0 do
    put_in(state.data_wait.cue, %{cue | after_sequence: sequence, until: grace()})
  end

  def accepted(state, _, _, _, _), do: state

  def started(
        %{
          speech_to_speech_capability: %{pid: pid, activation_id: activation},
          data_wait: %{
            participant_id: agent,
            activation_id: activation,
            cue: %__MODULE__{pid: pid, after_sequence: minimum} = cue
          }
        } = state,
        %{agent_id: agent, provider_turn: turn, source_sequence: sequence}
      )
      when is_integer(minimum) and sequence > minimum do
    put_in(state.data_wait.cue, %{cue | turn: {turn, sequence}, after_sequence: sequence})
  end

  def started(state, _), do: state

  def played(
        %{data_wait: %{id: id, cue: %__MODULE__{pid: pid}}} = state,
        pid,
        id,
        turn,
        sequence,
        played_ms
      ) do
    completed(state, %{provider_turn: turn, source_sequence: sequence}, played_ms)
  end

  def played(state, _, _, _, _, _), do: state

  def completed(
        %{
          speech_to_speech_capability: %{pid: pid, activation_id: activation},
          data_wait: %{
            activation_id: activation,
            cue: %__MODULE__{pid: pid, turn: {turn, sequence}}
          }
        } = state,
        %{provider_turn: turn, source_sequence: sequence},
        played_ms
      ) do
    DataPlayback.finish_cue(state, spoken?(played_ms))
  end

  def completed(state, _, _), do: state

  @doc false
  def spoken?(played_ms), do: is_integer(played_ms) and played_ms > 0

  # A provider may choose silence. Release a queued decision after the
  # launch grace, without truncating audio that has already begun.
  def reconcile(state, %{activation_id: activation, cue: %__MODULE__{pid: pid}} = wait) do
    case state.speech_to_speech_capability do
      %{activation_id: ^activation, pid: ^pid} -> check_grace(state, wait)
      _ -> DataPlayback.finish_cue(state, false)
    end
  end

  def reconcile(state, _), do: state

  defp check_grace(state, %{cue: %__MODULE__{turn: nil} = cue} = wait) do
    if System.monotonic_time(:millisecond) >= cue.until and DataPlayback.pending?(state, wait) and
         not Map.has_key?(state.sts_tool_calls, cue.call),
       do: DataPlayback.finish_cue(state, false),
       else: state
  end

  defp check_grace(state, _), do: state

  defp grace, do: System.monotonic_time(:millisecond) + @grace_ms
end
