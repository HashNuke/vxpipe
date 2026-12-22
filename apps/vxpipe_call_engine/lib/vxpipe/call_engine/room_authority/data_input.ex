defmodule Vxpipe.CallEngine.RoomAuthority.DataInput do
  @moduledoc "Keeps a lookup's caller input gate on the original connection and activation."
  # A provider may observe onset before the selected transcript source.
  # Check the physical input before charging the budget, then close it
  # atomically with the second check after the writer reserves an ID.
  def available?(state, ctx, id) do
    binding = state.speech_to_speech_capability
    connection = state.connections[ctx.connection_id]

    not match?(%{speech_to_text: %{turn: turn}} when is_map(turn), connection) and
      map_size(state.sts_caller_turns) == 0 and
      not match?(%{activity_turn: %{intervals: _}}, binding) and
      available_native?(binding, ctx, id)
  end

  defp available_native?(nil, _, _), do: true

  defp available_native?(
         %{pid: pid, activation_id: activation},
         %{activation_id: activation} = ctx,
         id
       ) do
    GenServer.call(pid, {:data_input, activation, id, Map.get(ctx, :native_call)}, 160)
  catch
    :exit, _ ->
      if id, do: send(pid, {:vxpipe_data_wait_gate, self(), activation, id, :end})
      false
  end

  defp available_native?(_, _, _), do: false

  def foreground(%{data_playback: %{player: player}} = state, nil) do
    # The monitor releases caller input only after the player has
    # interrupted its sink. Its death cannot strand the continuation.
    Vxpipe.CallEngine.WaitSounds.Player.stop(player)
    %{state | data_wait: nil}
  end

  def foreground(state, wait) do
    if state.data_wait != wait,
      do: Vxpipe.CallEngine.RoomAuthority.DataPlayback.cancel(state.data_wait)

    target = wait || state.data_wait
    if target, do: apply_gate(state, target, if(wait, do: :begin, else: :end))
    %{state | data_wait: wait}
  end

  def release(state, wait), do: apply_gate(state, wait, :end)

  def rebind(%{data_wait: nil}), do: :ok
  def rebind(state), do: apply_gate(state, state.data_wait, :begin)

  defp apply_gate(state, wait, phase) do
    {id, attachment} = wait.connection

    case state.speech_to_speech_capability do
      %{pid: pid, activation_id: activation} = binding when activation == wait.activation_id ->
        send(pid, {:vxpipe_data_wait_gate, self(), activation, wait.id, phase})
        gate_media(Map.get(binding, :ingress), wait.id, phase)

      _ ->
        :ok
    end

    # Gate the recognizer even when it also controls native endpointing.
    # Otherwise its first signal could arrive long after playback stops.
    case state.connections[id] do
      %{attachment: ^attachment, speech_to_text: %{ingress: ingress}} ->
        gate_media(ingress, wait.id, phase)

      _ ->
        :ok
    end

    :ok
  end

  defp gate_media(pid, id, phase) when is_pid(pid), do: send(pid, {:vxpipe_wait_input, id, phase})
  defp gate_media(_, _, _), do: :ok
end
