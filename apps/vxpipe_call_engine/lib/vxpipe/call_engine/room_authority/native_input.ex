defmodule Vxpipe.CallEngine.RoomAuthority.NativeInput do
  @moduledoc "Binds an early lookup to one caller turn without reserving a request or blocking the room."

  alias Vxpipe.CallEngine.RoomAuthority.DataWait

  def token(%{sts_caller_turns: turns, sts_last_input: latest}) do
    case Map.values(turns) do
      [] -> token_id(latest)
      [turn] -> turn.command_id
      _ -> :ambiguous
    end
  end

  defp token_id({:recognizing, id}), do: id
  defp token_id(id), do: id

  def external_start(state, connection_id, turn) do
    case state.speech_to_speech_capability do
      %{connection_id: ^connection_id} ->
        %{state | sts_last_input: {:recognizing, turn.command_id}}

      _ ->
        state
    end
  end

  def external_final(state, %{final: true} = event, recipients) do
    case state.speech_to_speech_capability do
      %{connection_id: id, participant_id: agent} when id == event.connection_id ->
        if eligible?(
             state.sts_last_input,
             {:recognizing, event.command_id},
             String.trim(event.text) != "",
             match?(%MapSet{}, recipients) and MapSet.member?(recipients, agent)
           ),
           do: %{state | sts_last_input: event.command_id},
           else: %{state | sts_last_input: :unavailable}

      _ ->
        state
    end
  end

  def external_final(state, _, _), do: state

  @doc false
  def eligible?(current, id, text?, permitted?), do: current == id and text? and permitted?

  def admit(state, %{native_turn: id} = ctx, from) when not is_nil(id) do
    case Map.get(state.connections, ctx.connection_id) do
      nil ->
        {:reply, {:error, :forbidden}, state}

      %{speech_to_text: %{turn: %{command_id: ^id, lookup: nil}}}
      when {:recognizing, id} == state.sts_last_input ->
        {:noreply,
         put_in(state.connections[ctx.connection_id].speech_to_text.turn.lookup, {ctx, from})}

      %{speech_to_text: %{turn: turn}} when not is_nil(turn) ->
        {:reply, {:error, :forbidden}, state}

      _ ->
        admit_native(state, ctx, from, id)
    end
  end

  def admit(state, ctx, from), do: DataWait.reserve(state, ctx, from)

  defp admit_native(state, ctx, from, id) do
    case Map.to_list(state.sts_caller_turns) do
      [] when is_binary(id) and id == state.sts_last_input ->
        DataWait.reserve(state, ctx, from)

      [{key, %{command_id: ^id, lookup: nil}}] ->
        {:noreply, put_in(state.sts_caller_turns[key].lookup, {ctx, from})}

      _ ->
        {:reply, {:error, :forbidden}, state}
    end
  end

  @doc false
  def ready?(permitted, remaining, latest, command),
    do: permitted and remaining == 0 and latest == command

  def complete(state, key, turn) do
    remaining = Map.delete(state.sts_caller_turns, key)

    accepted =
      ready?(turn.permitted_final?, map_size(remaining), state.sts_last_input, turn.command_id)

    input =
      if accepted or state.sts_last_input != turn.command_id,
        do: state.sts_last_input,
        else: :unavailable

    state = %{state | sts_caller_turns: remaining, sts_last_input: input}

    resume(state, turn)
  end

  def resume(state, turn) do
    case turn.lookup do
      nil ->
        state

      {ctx, from} ->
        case DataWait.admit(state, ctx, from) do
          {:noreply, state} ->
            state

          {:reply, result, state} ->
            GenServer.reply(from, result)
            state
        end
    end
  end
end
