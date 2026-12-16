defmodule Vxpipe.CallEngine.RoomAuthority.VariableEvents do
  @moduledoc """
  Keeps data request continuations in room order. The room accepts private
  input at an idle boundary and retains it across a lost acknowledgement.
  No caller event, transcript or synthetic tool completion is produced.
  """
  alias Vxpipe.CallEngine.AgentRuntime.Coordinator
  alias Vxpipe.CallEngine.{CallVariables, Id}
  alias Vxpipe.CallEngine.Command.SendText
  alias Vxpipe.CallEngine.DataRequest.Notice

  alias Vxpipe.CallEngine.RoomAuthority.{
    AgentOutput,
    CallerIdle,
    DataWait,
    Entry,
    TurnState,
    VariableUpdates
  }

  @derive {Inspect, only: [:notice]}
  @retry_ms 75
  defstruct [:notice, :wait, :input, :ticket, :command, delay: @retry_ms, started?: false]

  def enqueue(state, %Notice{} = notice) do
    if notice.incarnation_id == state.snapshot.incarnation_id and
         CallVariables.whereis(notice.incarnation_id) == notice.writer and
         not Enum.any?(state.data_events, &(&1.notice.event_id == notice.event_id)) do
      {wait, state} = DataWait.notice(state, notice)
      events = state.data_events ++ [%__MODULE__{notice: notice, wait: wait}]
      drain(%{state | data_events: events})
    else
      state
    end
  end

  # Only an explicit deferral is safe to retry. Process loss can leave
  # submission uncertain, so release the reservation without replaying it.
  def dispatched(%{data_dispatch: {ref, pid, entry}} = state, pid, event, :started)
      when entry.notice.event_id == event do
    _ = request(entry.notice, {:consumed, entry.ticket})
    state = DataWait.consumed(state, entry.notice)

    if entry.command != nil and TurnState.active?(state, entry.command) do
      # Keep the monitor until playout settles. The room no longer needs
      # the private input once the coordinator owns it.
      %{state | data_dispatch: {ref, pid, %{entry | started?: true, input: nil}}}
    else
      Process.demonitor(ref, [:flush])
      CallerIdle.reconcile(%{state | data_dispatch: nil})
    end
  end

  def dispatched(%{data_dispatch: {ref, pid, entry}} = state, pid, event, result)
      when entry.notice.event_id == event and result in [:stale, :lost, :deferred] do
    Process.demonitor(ref, [:flush])
    state = %{state | data_dispatch: nil}

    state =
      case {result, entry.command} do
        {_, nil} -> state
        {:lost, command} -> AgentOutput.retire_lost_turn(state, command)
        {_, command} -> TurnState.delete(state, command)
      end

    cond do
      result == :deferred and current?(state, entry.notice) ->
        state = %{state | data_events: [backoff(entry) | state.data_events]}
        if state.data_event_timer, do: state, else: schedule(state)

      result in [:stale, :deferred] ->
        _ = request(entry.notice, :withdraw)
        CallerIdle.reconcile(state)

      true ->
        _ = request(entry.notice, {:consumed, entry.ticket})
        state |> DataWait.consumed(entry.notice) |> CallerIdle.reconcile()
    end
  end

  def dispatched(state, _, _, _), do: state

  defp backoff(entry), do: %{entry | delay: min(entry.delay * 2, 1_000)}

  def retry(%{data_event_timer: timer} = state, timer),
    do:
      %{state | data_event_timer: nil}
      |> Vxpipe.CallEngine.RoomAuthority.DataPlayback.reconcile()
      |> drain()

  def retry(state, _), do: state

  defp drain(%{data_event_timer: timer} = state) when is_reference(timer), do: state
  defp drain(%{data_events: []} = state), do: CallerIdle.reconcile(state)

  defp drain(%{data_events: [entry | rest]} = state) do
    case dispatch(state, entry) do
      :stale -> drain(DataWait.stale(%{state | data_events: rest}, entry))
      :discard -> drain(DataWait.discard(%{state | data_events: rest}, entry.notice))
      {:ok, next} -> schedule(%{next | data_events: rest})
      {:wait, entry} -> schedule(%{state | data_events: [%{entry | delay: @retry_ms} | rest]})
      {:retry, entry} -> schedule(%{state | data_events: [backoff(entry) | rest]})
    end
  end

  defp schedule(%{data_events: []} = state), do: CallerIdle.reconcile(state)

  defp schedule(%{data_events: [entry | _]} = state) do
    timer = :erlang.start_timer(entry.delay, self(), :data_request_delivery)
    CallerIdle.reconcile(%{state | data_event_timer: timer})
  end

  defp attached?(state, notice) do
    {id, attachment} = notice.connection
    connection = Map.get(state.connections, id)

    match?(%{admission: :main, attachment: ^attachment}, connection) and
      connection.participant_id == notice.caller_id and
      MapSet.member?(state.participant_ids, notice.caller_id)
  end

  defp current?(state, notice) do
    notice.status != :retry and
      VariableUpdates.recipients(state)[notice.participant_key] == notice.participant_id and
      VariableUpdates.activation(state) == notice.activation_id
  end

  defp dispatch(state, %{notice: notice} = entry) do
    connection = Map.get(state.connections, elem(notice.connection, 0))

    ready? = capable?(state, notice) and idle?(state, connection)

    case route(current?(state, notice), attached?(state, notice), ready?) do
      :withdraw ->
        withdraw(state, entry)

      :wait ->
        {:wait, entry}

      :ready ->
        prepare(state, entry, connection)
    end
  end

  # A committed event may race a one-for-all restart. Retry only
  # while the original attachment, roster and activation are unchanged.
  # Each retry still has to pass the complete current-recipient check.
  defp withdraw(state, %{notice: notice, delay: delay} = entry) do
    if delay < 1_000 and notice.status != :retry and attached?(state, notice) and
         state.pending_participant_transfer == nil and capable?(state, notice) and
         MapSet.member?(state.participant_ids, notice.participant_id) and
         not MapSet.member?(state.committed_departures, notice.participant_id) do
      {:retry, entry}
    else
      case request(notice, :withdraw) do
        :retry -> {:retry, entry}
        _ -> :discard
      end
    end
  end

  @doc false
  def route(true, true, true), do: :ready
  def route(true, true, false), do: :wait
  def route(_, _, _), do: :withdraw

  defp capable?(
         %{
           text_capability: %{module: Coordinator, participant_id: id, activation_id: activation}
         },
         %{participant_id: id, activation_id: activation}
       ),
       do: true

  defp capable?(
         %{
           speech_to_speech_ready?: true,
           speech_to_speech_capability: %{
             participant_id: id,
             activation_id: activation,
             connection_id: connection,
             pid: pid
           }
         },
         %{participant_id: id, activation_id: activation, connection: {connection, _}}
       )
       when is_pid(pid), do: true

  defp capable?(_, _), do: false

  defp idle?(state, connection) do
    state.data_wait == nil and state.data_playback == nil and state.data_dispatch == nil and
      state.startup_ready? and
      state.pending_participant_transfer == nil and
      state.action_announcement == nil and MapSet.size(state.held_participant_ids) == 0 and
      Entry.admission(state) == :open and state.first_message.status == :completed and
      map_size(state.agent_turns) == 0 and map_size(state.sts_turns) == 0 and
      map_size(state.sts_tool_calls) == 0 and map_size(state.sts_caller_turns) == 0 and
      state.idle_wait == nil and map_size(state.background_tool_calls) == 0 and
      not speaking?(connection)
  end

  defp speaking?(%{speech_to_text: %{turn: turn}}) when not is_nil(turn), do: true
  defp speaking?(_), do: false

  defp prepare(state, %{ticket: nil, notice: notice} = entry, _connection) do
    case request(notice, :prepare) do
      {:ok, input, ticket} ->
        accept(state, %{entry | input: input, ticket: ticket})

      {:error, :stale} ->
        :stale

      :retry ->
        {:retry, entry}
    end
  end

  defp prepare(state, entry, _), do: accept(state, entry)

  defp accept(state, entry) do
    case request(entry.notice, {:accept, entry.ticket}) do
      :ok -> continue(DataWait.accepted(state, entry.notice), entry)
      {:error, :stale} -> :stale
      :retry -> {:retry, entry}
    end
  end

  defp request(notice, operation) do
    CallVariables.data_event(notice.writer, notice, operation)
  catch
    :exit, {:timeout, _} -> :retry
    :exit, _ -> {:error, :stale}
  end

  # Reserve the turn before sending. Later interrupts come from the same
  # room process and reach this coordinator after the dispatch, even if the
  # request supervisor is temporarily blocked.
  defp continue(%{text_capability: %{module: Coordinator, pid: pid}} = state, entry) do
    connection = Map.fetch!(state.connections, elem(entry.notice.connection, 0))
    {:ok, command} = command(state, connection, entry.notice)

    case GenServer.whereis(pid) do
      coordinator when is_pid(coordinator) ->
        entry = %{entry | command: command}
        monitor = Process.monitor(coordinator)
        state = TurnState.put(state, command)
        :ok = Coordinator.data_event(coordinator, entry)
        {:ok, %{state | data_dispatch: {monitor, coordinator, entry}}}

      nil ->
        {:retry, entry}
    end
  end

  # Native speech announces its own response turns. There is no synthetic
  # SendText command to reserve or retire on this path.
  defp continue(%{speech_to_speech_capability: %{pid: pid}} = state, entry) when is_pid(pid) do
    monitor = Process.monitor(pid)
    send(pid, {:vxpipe_data_dispatch, self(), entry})
    {:ok, %{state | data_dispatch: {monitor, pid, entry}}}
  end

  defp continue(_, entry), do: {:retry, entry}

  defp command(state, connection, notice) do
    {id, attachment} = notice.connection

    SendText.new(
      tenant_id: state.snapshot.tenant_id,
      actor_id: connection.actor_id,
      room_id: state.snapshot.room_id,
      incarnation_id: state.snapshot.incarnation_id,
      participant_id: notice.caller_id,
      connection_id: id,
      attachment: attachment,
      correlation_id: Id.generate(:turn),
      content: "Data request update",
      run_immediately: false,
      audio_response: true,
      deadline: DateTime.add(DateTime.utc_now(), 5, :second),
      tenant_timezone: state.snapshot.tenant_timezone
    )
  end
end
