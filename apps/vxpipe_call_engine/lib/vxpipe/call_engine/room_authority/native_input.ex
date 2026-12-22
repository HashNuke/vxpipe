defmodule Vxpipe.CallEngine.RoomAuthority.NativeInput do
  @moduledoc "Binds an early lookup to one caller turn without reserving a request or blocking the room."

  alias Vxpipe.CallEngine.RoomAuthority.DataWait

  def token(%{sts_caller_turns: turns, sts_last_input: latest}) do
    case Map.values(turns) do
      [] -> latest
      [turn] -> turn.command_id
      _ -> :ambiguous
    end
  end

  def admit(state, %{native_turn: id} = ctx, from) when not is_nil(id) do
    case Map.to_list(state.sts_caller_turns) do
      [] when is_binary(id) and id == state.sts_last_input ->
        DataWait.reserve(state, ctx, from)

      [{key, %{command_id: ^id, lookup: nil}}] ->
        {:noreply, put_in(state.sts_caller_turns[key].lookup, {ctx, from})}

      _ ->
        {:reply, {:error, :forbidden}, state}
    end
  end

  def admit(state, ctx, from), do: DataWait.reserve(state, ctx, from)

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
