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

  # Earlier finals cannot replace the newest command, even when several are pending.
  def latest(state), do: token_id(state.sts_last_input)

  defp token_id({:recognizing, id}), do: id
  defp token_id(id), do: id

  def external_start(state, connection_id, turn) do
    case state.speech_to_speech_capability do
      %{connection_id: ^connection_id} ->
        %{state | sts_trigger: nil, sts_last_input: {:recognizing, turn.command_id}}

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
        after_preamble(state, ctx, from)

      [{key, %{command_id: ^id, lookup: nil}}] ->
        {:noreply, put_in(state.sts_caller_turns[key].lookup, {ctx, from})}

      _ ->
        {:reply, {:error, :forbidden}, state}
    end
  end

  # A provider can speak before proposing a lookup. Do not treat this audio
  # as the acknowledgement of a request that does not exist yet.
  defp after_preamble(state, ctx, from) do
    case Map.to_list(state.sts_turns) do
      [] ->
        DataWait.reserve(state, ctx, from)

      [{key, %{lookup: nil} = output}]
      when not output.overlapped? or output.caller_token != ctx.native_turn ->
        {:noreply, put_in(state.sts_turns[key].lookup, {ctx, from})}

      _ ->
        {:reply, {:error, :forbidden}, state}
    end
  end

  # An interruption may arrive before the recognizer releases a proposal
  # to the output turn. Retire it wherever it is currently parked.
  def settled(state, turn, completed?) do
    state = if completed?, do: state, else: cancel_input(state, Map.get(turn, :caller_token))
    settle_output(state, turn, completed?)
  end

  defp settle_output(state, %{lookup: {ctx, from}} = turn, completed?) do
    # A previous response may retire after the next caller has finished.
    prior? = turn.caller_token != ctx.native_turn

    if release?(
         prior? or completed?,
         not prior? and turn.overlapped?,
         map_size(state.sts_turns),
         ctx.native_turn,
         state.sts_last_input
       ) do
      resume(state, turn)
    else
      GenServer.reply(from, {:error, :forbidden})
      state
    end
  end

  defp settle_output(state, _, _), do: state

  defp cancel_input(state, token) when is_binary(token) do
    turns =
      Map.new(state.sts_caller_turns, fn {key, input} ->
        {key, if(input.command_id == token, do: cancel(input), else: input)}
      end)

    state = %{state | sts_caller_turns: turns}
    id = state.speech_to_speech_capability.connection_id

    case state.connections[id] do
      %{speech_to_text: %{turn: %{command_id: ^token, lookup: {_, _}} = input}} ->
        put_in(state.connections[id].speech_to_text.turn, cancel(input))

      _ ->
        state
    end
  end

  defp cancel_input(state, _), do: state

  defp cancel(%{lookup: {_, from}} = turn) do
    GenServer.reply(from, {:error, :forbidden})
    %{turn | lookup: nil}
  end

  defp cancel(turn), do: turn

  @doc false
  def release?(completed?, overlapped?, pending, original, current),
    do: completed? and not overlapped? and pending == 0 and original == current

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

    resume_caller(state, turn)
  end

  def resume_caller(state, turn) do
    state
    |> Vxpipe.CallEngine.RoomAuthority.NativeTrigger.resume(turn.command_id)
    |> resume(turn)
  end

  defp resume(state, turn) do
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
