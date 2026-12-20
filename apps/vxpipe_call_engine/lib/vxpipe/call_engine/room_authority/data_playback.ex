defmodule Vxpipe.CallEngine.RoomAuthority.DataPlayback do
  @moduledoc "Starts the caller’s private wait loop after the matching announcement has played."

  alias Vxpipe.CallEngine.{Id, RoomCapabilitySupervisor}
  alias Vxpipe.CallEngine.Command.ContinueAgent
  alias Vxpipe.CallEngine.RoomAuthority.{AgentOutput, DataInput, State, TurnState}

  # An immediate callback can arrive before the tool has even returned.
  # The room retains the gate from reservation through the matching turn.
  # If the runtime never starts that turn, release a waiting response.
  @cue_start_ms 5_000

  def arm(%{text_capability: %{pid: server}}, wait, %{command_id: source} = ctx)
      when is_binary(source) do
    case GenServer.whereis(server) do
      nil ->
        wait

      pid ->
        cue = %{
          monitor: Process.monitor(pid),
          source: source,
          source_turn: {ctx.connection_id, Map.get(ctx, :correlation_id), source},
          command: nil,
          until: System.monotonic_time(:millisecond) + @cue_start_ms
        }

        %{wait | cue: cue}
    end
  end

  def arm(
        %{speech_to_speech_capability: %{activation_id: activation}} = state,
        %{activation_id: activation} = wait,
        %{command_id: source}
      )
      when is_binary(source),
      do: Vxpipe.CallEngine.RoomAuthority.NativeCue.arm(state, wait)

  def arm(_, wait, _), do: wait

  def announcing?(%{data_wait: %{id: id, cue: cue}}, %{id: id}), do: cue != nil
  def announcing?(_, _), do: false

  # Reserve this attachment as soon as its cue settles, including a silent
  # wait or a player still starting. On release the player owns the sink
  # until its interrupt finishes, even though the foreground wait is gone.
  def output_allowed?(%{connection: connection, audible?: true}, _, connection), do: false
  def output_allowed?(_, %{wait: %{connection: connection}}, connection), do: false
  def output_allowed?(_, _, _), do: true

  # Terminal actions use a different synthesizer path. They cannot queue
  # behind the lookup's own cue and race the player when it completes.
  def action_allowed?(%{connection: connection}, _, connection), do: false
  def action_allowed?(_, playback, connection), do: output_allowed?(nil, playback, connection)

  def started(
        %{data_wait: %{tool_call_id: id, cue: %{source: source} = cue}} = state,
        %ContinueAgent{tool_call_id: id, source_command_id: source} = command
      ),
      do: put_in(state.data_wait.cue, %{cue | command: command})

  def started(state, _), do: state

  def cancel(%{cue: %{monitor: ref}}), do: Process.demonitor(ref, [:flush])
  def cancel(_), do: :ok

  # Registration can precede completion of the caller turn. A dead
  # coordinator cannot finish that turn or its announcement continuation.
  def lost(%{data_wait: %{cue: cue}} = state) do
    continuation = if cue.command, do: TurnState.key(cue.command)
    keys = lost_turns(cue.source_turn, continuation)

    Enum.reduce(keys, finish_cue(state, false), fn key, acc ->
      case Map.fetch(acc.agent_turns, key) do
        {:ok, turn} -> AgentOutput.retire_lost_turn(acc, turn.command)
        :error -> acc
      end
    end)
  end

  @doc false
  def lost_turns(source, nil), do: [source]
  def lost_turns(source, continuation), do: [source, continuation]

  def failed(%{data_wait: %{tool_call_id: id, cue: %{command: nil}}} = state, id),
    do: finish_cue(state, false)

  def failed(state, _), do: state

  def reconcile(%{data_wait: %{cue: %{command: nil, until: until}} = wait} = state) do
    if System.monotonic_time(:millisecond) >= until and pending?(state, wait) and
         not running?(state, wait.tool_call_id) do
      # There is at most one retired cue per bounded attempt. Fence only
      # the original source command, even if a model reuses a tool ID.
      retired = MapSet.put(state.retired_data_cues, {wait.cue.source, wait.tool_call_id})
      finish_cue(%{state | retired_data_cues: retired}, false)
    else
      state
    end
  end

  def reconcile(state),
    do: Vxpipe.CallEngine.RoomAuthority.NativeCue.reconcile(state, state.data_wait)

  defp running?(state, id) do
    Map.has_key?(state.background_tool_calls, id) or
      Enum.any?(state.agent_turns, fn {_, turn} -> Map.has_key?(turn.active_tool_calls, id) end)
  end

  def pending?(state, wait), do: Enum.any?(state.data_events, &match_notice?(&1, wait))

  defp match_notice?(entry, wait),
    do: entry.notice.request_id == wait.id and entry.notice.status != :retry

  def completed(
        %{data_wait: %{cue: %{command: %ContinueAgent{} = command}}} = state,
        %{command: command} = turn
      ),
      do: finish_cue(state, Map.get(turn, :spoken?, false))

  def completed(state, _), do: state

  def finish_cue(%{data_wait: wait} = state, spoken?) do
    cancel(wait)
    wait = %{wait | cue: nil, audible?: spoken?}
    # A callback may replace a queued delivery failure. Keep the cue on
    # the original deadline too, in case the callback is later withdrawn.
    state = %{
      state
      | data_wait: wait,
        data_deadlines: Map.replace(state.data_deadlines, wait.id, wait)
    }

    cond do
      pending?(state, wait) ->
        # A reply arrived before playout ended. Release the microphone
        # only now and remember the cue in case the reply is withdrawn.
        events =
          Enum.map(state.data_events, fn entry ->
            if match_notice?(entry, wait),
              do: %{entry | wait: wait},
              else: entry
          end)

        DataInput.foreground(%{state | data_events: events}, nil)

      spoken? ->
        announced(state, wait.tool_call_id)

      true ->
        state
    end
  end

  def announced(%{data_wait: %{tool_call_id: id} = wait, data_playback: nil} = state, id) do
    {connection_id, attachment} = wait.connection
    plan = state.participant_transfer_runtime.plan
    assets = plan.wait_sound_assets

    with true <-
           eligible?(
             State.waiting_for_data?(state),
             System.monotonic_time(:millisecond) < wait.deadline,
             state.pending_participant_transfer == nil
           ),
         %{admission: :main, attachment: ^attachment, output_sink: sink} = connection
         when is_pid(sink) <-
           Map.get(state.connections, connection_id),
         digest when is_binary(digest) <- assets.slots.transfer_to_agent,
         {:ok, asset} <- Map.fetch(assets.assets, digest) do
      play(state, wait, connection_id, connection, asset)
    else
      _ -> state
    end
  end

  def announced(state, _), do: state

  @doc false
  def eligible?(true, true, true), do: true
  def eligible?(_, _, _), do: false

  defp play(state, wait, id, connection, asset) do
    options = [
      owner: self(),
      episode_id: Id.generate(:event),
      tenant_id: state.snapshot.tenant_id,
      room_id: state.snapshot.room_id,
      participant_id: connection.participant_id,
      connection_generation: id,
      output_generation: Map.get(connection, :output_generation, 0),
      attempt_id: wait.id,
      phase: :data_request,
      sinks: %{id => connection.output_sink},
      asset: asset
    ]

    incarnation = state.snapshot.incarnation_id
    episode = Keyword.fetch!(options, :episode_id)

    case Task.Supervisor.start_child(Vxpipe.CallEngine.ReadinessTaskSupervisor, fn ->
           RoomCapabilitySupervisor.start_wait_audio(incarnation, options)
         end) do
      {:ok, _task} -> %{state | data_wait: %{wait | episode: episode}}
      _ -> state
    end
  catch
    :exit, _ -> state
  end

  def prepared(
        %{data_wait: %{episode: episode} = wait, data_playback: nil} = state,
        player,
        episode
      )
      when is_binary(episode) do
    if eligible?(
         State.waiting_for_data?(state),
         System.monotonic_time(:millisecond) < wait.deadline,
         state.pending_participant_transfer == nil
       ) do
      playback = %{player: player, monitor: Process.monitor(player), wait: wait}
      Vxpipe.CallEngine.WaitSounds.Player.resume(player)
      %{state | data_playback: playback}
    else
      discard(state, player)
    end
  end

  def prepared(state, player, _), do: discard(state, player)

  defp discard(state, player) do
    Vxpipe.CallEngine.WaitSounds.Player.stop(player)
    state
  end
end
