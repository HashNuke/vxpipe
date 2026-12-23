defmodule Vxpipe.CallEngine.RoomAuthority.ParticipantTransfer.HumanMediaHandoff do
  @moduledoc false

  alias Vxpipe.CallEngine.Media.{OutputSink, PreparedConnection}
  alias Vxpipe.CallEngine.MediaPolicy.Authority
  alias Vxpipe.CallEngine.Readiness.{Collector, Inventory, Preparation, Probe, RoomInventory}
  alias Vxpipe.CallEngine.{RoomAuthority, RoomCapabilitySupervisor, Telemetry}
  alias Vxpipe.CallEngine.WaitSounds.Player

  @readiness_check_interval_ms 100

  def run(stage, scope, payload) do
    started_at = Telemetry.started_at()

    result =
      try do
        execute(stage, scope, payload)
      rescue
        _exception -> {:error, :handoff_unavailable}
      catch
        :exit, _reason -> {:error, :handoff_unavailable}
      end

    outcome =
      case result do
        {:ok, _value} -> :ok
        {:error, :deadline_elapsed} -> :timeout
        _failure -> :failed
      end

    observation_stage = if stage == :refresh_audience, do: :audience, else: stage
    Telemetry.transfer_phase_stop(started_at, observation_stage, outcome)
    result
  end

  defp execute(:audience, phase, request) do
    scope =
      Map.merge(
        Map.take(phase, [:owner, :attempt_id, :deadline_ms]),
        %{generation: System.unique_integer([:positive, :monotonic])}
      )

    with {:ok, binding} <- RoomAuthority.readiness_binding(phase.authority),
         policy = Authority.snapshot(binding.policy_authority),
         {:ok, connections} <- capture_connections(binding, policy.present_participant_ids),
         :ok <-
           each(connections, fn {_id, connection} ->
             connection.adapter.hold(connection, scope)
           end),
         {:ok, waits} <- play(connections, binding, scope, request, :wait, phase.owner) do
      {:ok, %{scope: scope, connections: connections, waits: waits}}
    end
  end

  defp execute(:recover, phase, %{request: request, cause: cause, text_to_speech: text_to_speech}) do
    scope =
      Map.merge(
        Map.take(phase, [:owner, :attempt_id, :deadline_ms]),
        %{generation: System.unique_integer([:positive, :monotonic])}
      )

    with {:ok, binding} <- RoomAuthority.readiness_binding(phase.authority),
         policy = Authority.snapshot(binding.policy_authority),
         true <- MapSet.member?(policy.present_participant_ids, request.source_participant_id),
         {:ok, candidate} <-
           Authority.preview_presence(binding.policy_authority, policy.present_participant_ids),
         {:ok, connections} <- capture_connections(binding, policy.present_participant_ids),
         :ok <-
           each(connections, fn {_id, connection} ->
             connection.adapter.recover(connection, scope)
           end),
         {:ok, graph} <- Preparation.run(phase.authority, candidate, remaining(scope)),
         {:ok, collector} <- collect(graph.resources, binding, scope),
         :ok <- await_ready(collector, scope, [], {phase, :recovering, nil}),
         :ok <- clear(connections),
         {:ok, cues} <- recovery_cues(cause, connections, binding, scope, request),
         :ok <- await_players(cues, :completed, scope, collector),
         :ok <- Collector.refresh(collector),
         :ok <- await_ready(collector, scope),
         :ok <- RoomInventory.validate(phase.authority, graph.inventory, remaining(scope)),
         :ok <-
           each(connections, fn {id, connection} ->
             demand = Map.fetch!(graph.inventory.inventory.connections, id).demand
             connection.adapter.release(connection, scope, demand)
           end) do
      {:ok, %{connections: connections, scope: scope, text_to_speech: text_to_speech}}
    else
      false -> {:error, :source_unavailable}
      error -> error
    end
  end

  defp execute(:refresh_audience, phase, audience) do
    with {:ok, binding} <- RoomAuthority.readiness_binding(phase.authority),
         policy = Authority.snapshot(binding.policy_authority),
         {:ok, connections} <- capture_connections(binding, policy.present_participant_ids),
         :ok <- hold(Map.drop(connections, Map.keys(audience.connections)), audience.scope),
         {:ok, waits} <-
           reconcile_waits(
             audience,
             connections,
             binding,
             audience.scope,
             phase.audience_request,
             phase.owner
           ) do
      {:ok, %{audience | connections: connections, waits: waits}}
    end
  end

  defp execute(:prepare, phase, %{request: request, ready: ready}) do
    with {:ok, waits} <- play(ready.connections, ready.binding, ready.scope, request, :wait),
         {:ok, collector} <- collect(ready.graph.resources, ready.binding, ready.scope),
         {:ok, ready} <- prepare_release(Map.put(ready, :waits, waits), collector, phase, request) do
      report_progress(phase, :releasing, [])
      {:ok, Map.delete(ready, :waits)}
    end
  end

  defp execute(:prepare, phase, %{request: request, preparation: preparation}) do
    audience = phase.audience
    scope = audience.scope

    with {:ok, prepared} <-
           prepare_graph(Map.put(audience, :participant, preparation.participant), phase, request),
         {:ok, collector} <- collect(prepared.graph.resources, prepared.binding, scope),
         {:ok, ready} <- prepare_release(prepared, collector, phase, request) do
      report_progress(phase, :releasing, [])
      {:ok, Map.delete(ready, :waits)}
    end
  end

  defp execute(:release, phase, ready) do
    with :ok <-
           each(ready.connections, fn {_id, binding} ->
             if binding.attachment.admission == :transfer_preparation,
               do: binding.adapter.adopt(binding, ready.scope),
               else: :ok
           end),
         {:ok, collector} <- collect(ready.graph.resources, ready.binding, ready.scope),
         {:ok, ready} <- validate_adopted_release(ready, collector, phase),
         :ok <-
           each(ready.connections, fn {id, binding} ->
             demand = Map.fetch!(ready.graph.inventory.inventory.connections, id).demand
             binding.adapter.release(binding, ready.scope, demand)
           end),
         :ok <- validate_inventory({phase.authority, ready.release_inventory}, ready.scope),
         :ok <- Probe.verify(ready.graph.resources, remaining(ready.scope)),
         :ok <- validate_inventory({phase.authority, ready.release_inventory}, ready.scope) do
      {:ok, ready}
    end
  end

  # Policy is already authoritative here, but no conversational gate has opened.
  # Retry only this closed side of release; a failure after any release stays fatal.
  defp validate_adopted_release(ready, collector, phase) do
    result =
      with policy <- Authority.snapshot(ready.binding.policy_authority),
           true <- policy == ready.candidate.snapshot,
           {:ok, candidate} <-
             Authority.preview_presence(
               ready.binding.policy_authority,
               policy.present_participant_ids
             ),
           {:ok, inventory} <-
             RoomInventory.capture(phase.authority, candidate, remaining(ready.scope)),
           :ok <- validate_release_connections(ready, inventory),
           :ok <- Collector.refresh(collector),
           :ok <- await_ready(collector, ready.scope, [], nil, {phase.authority, inventory}),
           :ok <- validate_inventory({phase.authority, inventory}, ready.scope) do
        {:ok, Map.put(ready, :release_inventory, inventory)}
      else
        false -> {:error, :stale_candidate}
        error -> error
      end

    case result do
      {:error, reason} when reason in [:stale_candidate, :room_changed, :binding_changed] ->
        request = phase.audience_request

        with {:ok, waits} <- play(ready.connections, ready.binding, ready.scope, request, :wait),
             prepared = ready |> Map.put(:adopted?, true) |> Map.put(:waits, waits),
             {:ok, prepared} <- refresh_preparation(prepared, collector, phase, request),
             {:ok, ready} <- prepare_release(prepared, collector, phase, request) do
          validate_adopted_release(Map.delete(ready, :waits), collector, phase)
        end

      other ->
        other
    end
  end

  defp validate_release_connections(ready, inventory) do
    prepared = Map.new(ready.connections, fn {id, binding} -> {id, binding.instance} end)

    current =
      Map.new(inventory.inventory.connections, fn {id, binding} -> {id, binding.instance} end)

    # A fresh inventory cannot certify outputs that never joined preparation and
    # cue playback. Refresh while every conversational gate is still closed.
    if prepared == current, do: :ok, else: {:error, :room_changed}
  end

  defp prepare_release(prepared, collector, phase, request) do
    with {:ok, ready} <-
           await_preparation(prepared, collector, phase, request, {phase, :preparing, nil}),
         :ok <- stop_waits(ready.waits, ready.scope),
         :ok <- clear(ready.connections) do
      cue_release(%{ready | waits: %{}}, collector, phase, request)
    end
  end

  @doc false
  def recovery_cue?(cause),
    do: cause not in [:transfer_guardrail_blocked, :transfer_guardrail_unavailable]

  defp recovery_cues(cause, connections, binding, scope, request) do
    if recovery_cue?(cause), do: play(connections, binding, scope, request, :cue), else: {:ok, []}
  end

  defp cue_release(ready, collector, phase, request) do
    with :ok <- report_progress(phase, :cue, []),
         {:ok, cues} <- play(ready.connections, ready.binding, ready.scope, request, :cue) do
      finish_cues(ready, cues, collector, phase, request)
    end
  end

  defp finish_cues(ready, cues, collector, phase, request) do
    scope = ready.scope
    inventory = {phase.authority, ready.graph.inventory}

    with :ok <- await_players(cues, :completed, scope, collector, inventory),
         :ok <- validate_inventory(inventory, scope),
         :ok <- Collector.refresh(collector),
         :ok <- await_ready(collector, scope, [], nil, inventory),
         :ok <- validate_inventory(inventory, scope) do
      {:ok, ready}
    else
      {:error, reason} when reason in [:stale_candidate, :room_changed] ->
        with :ok <- retire_waits(cues, scope),
             {:ok, binding} <- RoomAuthority.readiness_binding(phase.authority, remaining(scope)),
             policy = Authority.snapshot(binding.policy_authority, remaining(scope)),
             present =
               policy.present_participant_ids
               |> MapSet.delete(request.source_participant_id)
               |> MapSet.put(request.destination_participant_id),
             {:ok, connections} <- capture_connections(binding, present),
             :ok <- clear(connections) do
          prepare_release(ready, collector, phase, request)
        end

      error ->
        error
    end
  end

  defp prepare_media(phase, request, scope) do
    with {:ok, initial} <- RoomAuthority.readiness_binding(phase.authority, remaining(scope)),
         {:ok, receipts} <- prepare_private(initial, scope),
         {:ok, binding} <- RoomAuthority.readiness_binding(phase.authority, remaining(scope)),
         base = Authority.snapshot(binding.policy_authority, remaining(scope)),
         present =
           base.present_participant_ids
           |> MapSet.delete(request.source_participant_id)
           |> MapSet.put(request.destination_participant_id),
         {:ok, candidate} <-
           Authority.preview_presence(binding.policy_authority, present, remaining(scope)),
         {:ok, connections} <- capture_connections(binding, present) do
      {:ok,
       %{candidate: candidate, connections: connections, receipts: receipts, binding: binding}}
    end
  end

  defp await_preparation(prepared, collector, phase, request, progress) do
    with {:ok, prepared} <- reconcile_preparation(prepared, collector, phase, request) do
      # Notifications may describe resources removed by reconciliation. Read the
      # collector's current set before deciding whether the handoff can proceed.
      report = Collector.snapshot(collector)
      progress = report_readiness(progress, report.blockers)

      case report.status do
        :ready ->
          {:ok, prepared}

        # A newly attached transport can finish negotiation after its descriptor
        # was captured. Only the adopted, still-held path may replace that graph;
        # failed evidence itself is never promoted to ready.
        :failed when report.failure == :binding_changed and prepared.adopted? == true ->
          with {:ok, prepared} <- refresh_preparation(prepared, collector, phase, request) do
            await_preparation(prepared, collector, phase, request, progress)
          end

        :failed ->
          # A departing connection can fail its probe after the inventory check above.
          # Only a failure against the still-current graph can end this handoff.
          case reconcile_preparation(prepared, collector, phase, request) do
            {:ok, ^prepared} -> {:error, report.failure || :readiness_failed}
            {:ok, current} -> await_preparation(current, collector, phase, request, progress)
            error -> error
          end

        :preparing ->
          await_preparation_change(prepared, collector, phase, request, progress)
      end
    end
  end

  defp await_preparation_change(prepared, collector, phase, request, progress) do
    receive do
      {:vxpipe_readiness_changed, ^collector, _report} ->
        await_preparation(prepared, collector, phase, request, progress)

      {:vxpipe_wait_playback, player, _episode, {:failed, reason}} ->
        reconcile_failed_wait(prepared, player, reason, collector, phase, request, progress)

      {:DOWN, _monitor, :process, player, _reason} ->
        if player in Map.values(prepared.waits),
          do:
            reconcile_failed_wait(
              prepared,
              player,
              :playback_unavailable,
              collector,
              phase,
              request,
              progress
            ),
          else: await_preparation(prepared, collector, phase, request, progress)
    after
      min(remaining(prepared.scope), @readiness_check_interval_ms) ->
        await_preparation(prepared, collector, phase, request, progress)
    end
  end

  defp reconcile_failed_wait(prepared, player, reason, collector, phase, request, progress) do
    with {:ok, prepared} <- reconcile_preparation(prepared, collector, phase, request) do
      if player in Map.values(prepared.waits),
        do: {:error, reason},
        else: await_preparation(prepared, collector, phase, request, progress)
    end
  end

  defp reconcile_preparation(prepared, collector, phase, request) do
    if remaining(prepared.scope) == 0 do
      {:error, :deadline_elapsed}
    else
      case RoomInventory.validate(
             phase.authority,
             prepared.graph.inventory,
             remaining(prepared.scope)
           ) do
        :ok ->
          {:ok, prepared}

        {:error, reason} when reason in [:stale_candidate, :room_changed] ->
          refresh_preparation(prepared, collector, phase, request)

        error ->
          error
      end
    end
  end

  defp refresh_preparation(prepared, collector, phase, request) do
    with {:ok, prepared} <- prepare_graph(prepared, phase, request),
         {:ok, _diff} <-
           Collector.reconcile(collector, prepared.scope.attempt_id, prepared.graph.resources),
         do: {:ok, prepared}
  end

  defp prepare_graph(prepared, phase, request, retained \\ []) do
    result =
      if remaining(prepared.scope) == 0,
        do: {:error, :deadline_elapsed},
        else: prepare_current_graph(prepared, phase, request, retained)

    if match?({:error, _reason}, result),
      do: PreparedConnection.discard_preparations(retained)

    result
  end

  defp prepare_current_graph(%{adopted?: true} = prepared, phase, request, _retained) do
    scope = prepared.scope

    with {:ok, binding} <- RoomAuthority.readiness_binding(phase.authority, remaining(scope)),
         policy = Authority.snapshot(binding.policy_authority, remaining(scope)),
         true <-
           MapSet.member?(policy.present_participant_ids, request.destination_participant_id),
         false <- MapSet.member?(policy.present_participant_ids, request.source_participant_id),
         {:ok, candidate} <-
           Authority.preview_presence(
             binding.policy_authority,
             policy.present_participant_ids,
             remaining(scope)
           ),
         {:ok, connections} <- capture_connections(binding, policy.present_participant_ids),
         added = Map.drop(connections, Map.keys(prepared.connections)),
         :ok <- hold(added, scope),
         {:ok, waits} <- reconcile_waits(prepared, connections, binding, scope, request) do
      prepared = %{
        prepared
        | binding: binding,
          candidate: candidate,
          connections: connections,
          waits: waits
      }

      case Preparation.run(phase.authority, candidate, remaining(scope)) do
        {:ok, graph} ->
          {:ok, %{prepared | graph: graph}}

        {:error, reason} ->
          cond do
            preparation_changed?(reason) ->
              prepare_graph(prepared, phase, request)

            match?(%{kind: :media_connection, reason: :missing}, reason) ->
              wait_for_connection(prepared, phase, request, [])

            true ->
              {:error, reason}
          end
      end
    else
      changed when is_boolean(changed) -> {:error, :handoff_changed}
      error -> error
    end
  end

  defp prepare_current_graph(prepared, phase, request, retained) do
    scope = prepared.scope

    with {:ok, media} <- prepare_media(phase, request, scope),
         added = Map.drop(media.connections, Map.keys(prepared.connections)),
         :ok <- hold(added, scope),
         {:ok, waits} <-
           reconcile_waits(prepared, media.connections, media.binding, scope, request) do
      prepared = prepared |> Map.merge(media) |> Map.put(:waits, waits)

      options = Map.to_list(scope)
      held = Map.new(media.connections, fn {id, binding} -> {id, binding.instance} end)

      case Preparation.prepare_candidate(phase.authority, media.candidate, options, held) do
        {:ok, graph} ->
          _ = PreparedConnection.discard_preparations(retained -- graph.preparations)
          {:ok, Map.put(prepared, :graph, graph)}

        {:error, reason, partial} ->
          retained = Enum.uniq(retained ++ partial)

          cond do
            preparation_changed?(reason) ->
              prepare_graph(prepared, phase, request, retained)

            match?(%{kind: :media_connection, reason: :missing}, reason) ->
              wait_for_connection(prepared, phase, request, retained)

            true ->
              _ = PreparedConnection.discard_preparations(retained)
              {:error, reason}
          end
      end
    end
  end

  defp wait_for_connection(prepared, phase, request, retained) do
    report_progress(phase, :preparing, [:media])

    receive do
    after
      min(remaining(prepared.scope), @readiness_check_interval_ms) ->
        prepare_graph(prepared, phase, request, retained)
    end
  end

  defp preparation_changed?(reason) when reason in [:stale_candidate, :room_changed], do: true
  defp preparation_changed?(%{reason: reason}), do: preparation_changed?(reason)
  defp preparation_changed?(_reason), do: false

  defp hold(connections, scope),
    do: each(connections, fn {_id, connection} -> connection.adapter.hold(connection, scope) end)

  defp prepare_private(binding, scope) do
    binding.connections
    |> Enum.filter(fn {_id, connection} -> connection.transfer_attempt_id == scope.attempt_id end)
    |> Enum.reduce_while({:ok, %{}}, fn {id, connection}, {:ok, receipts} ->
      case GenServer.call(
             connection.pid,
             {:vxpipe_prepare_transfer_media, scope.attempt_id},
             remaining(scope)
           ) do
        {:ok, receipt} -> {:cont, {:ok, Map.put(receipts, id, receipt)}}
        error -> {:halt, error}
      end
    end)
  end

  defp capture_connections(binding, present) do
    binding.connections
    |> Enum.filter(fn {_id, connection} ->
      MapSet.member?(present, connection.participant_id) and
        Inventory.media_connection?(connection)
    end)
    |> Enum.reduce_while({:ok, %{}}, fn {id, connection}, {:ok, captured} ->
      case GenServer.call(connection.pid, :vxpipe_connection_readiness, 1_000) do
        {:ok, media} -> {:cont, {:ok, Map.put(captured, id, media)}}
        error -> {:halt, error}
      end
    end)
  end

  defp collect(resources, binding, scope) do
    RoomCapabilitySupervisor.start_readiness(binding.identity.incarnation_id,
      owner: self(),
      attempt_id: scope.attempt_id,
      deadline_ms: scope.deadline_ms,
      resources: resources
    )
  end

  defp await_ready(collector, scope, players \\ [], progress \\ nil, inventory \\ nil) do
    with :ok <- validate_inventory(inventory, scope) do
      receive do
        {:vxpipe_readiness_changed, ^collector, _notification} ->
          case Collector.snapshot(collector) do
            %{status: :ready} ->
              :ok

            %{status: :failed, failure: failure} ->
              {:error, failure || :readiness_failed}

            %{blockers: blockers} ->
              progress = report_readiness(progress, blockers)
              await_ready(collector, scope, players, progress, inventory)
          end

        {:vxpipe_wait_playback, player, _episode, {:failed, reason}} ->
          if player in players,
            do: {:error, reason},
            else: await_ready(collector, scope, players, progress, inventory)

        {:DOWN, _monitor, :process, player, _reason} ->
          if player in players and not completed_player?(player),
            do: {:error, :playback_unavailable},
            else: await_ready(collector, scope, List.delete(players, player), progress, inventory)
      after
        cue_check_timeout(inventory, scope) ->
          if inventory && remaining(scope) > 0,
            do: await_ready(collector, scope, players, progress, inventory),
            else: {:error, :deadline_elapsed}
      end
    end
  end

  defp completed_player?(player) do
    # The player sends completion before exiting. A readiness recheck can selectively
    # receive its DOWN first; leave the drain acknowledgement for await_players.
    receive do
      {:vxpipe_wait_playback, ^player, _episode, :completed} = completion ->
        send(self(), completion)
        true
    after
      0 -> false
    end
  end

  defp report_readiness(nil, _blockers), do: nil

  defp report_readiness({phase, status, previous}, blockers) do
    kinds = Vxpipe.CallEngine.Readiness.Blockers.kinds(blockers)
    if kinds != previous, do: report_progress(phase, status, kinds)
    {phase, status, kinds}
  end

  defp report_progress(phase, status, blockers) do
    send(
      phase.owner,
      {:vxpipe_transfer_progress, self(),
       %{
         phase: status,
         blockers: blockers,
         elapsed_ms: max(System.monotonic_time(:millisecond) - phase.started_at_ms, 0)
       }}
    )

    :ok
  end

  def play_for?(automatic, caller, mode), do: not automatic or (caller and mode == :wait)

  defp play(connections, binding, scope, request, mode, owner \\ self()) do
    assets = binding.plan.wait_sound_assets
    episode = System.unique_integer([:positive, :monotonic])

    connections
    |> output_connections()
    |> Enum.group_by(fn {_id, connection} -> connection.identity.participant_id end)
    |> Enum.reduce_while({:ok, %{}}, fn {participant, outputs}, {:ok, players} ->
      destination = Map.fetch!(binding.plan.participants, request.destination_flow_key)

      slot =
        cond do
          destination.kind == :agent -> :transfer_to_agent
          participant == request.destination_participant_id -> :transfer_joining
          true -> :transfer_to_human
        end

      automatic =
        match?(
          %Vxpipe.CallEngine.EntryHandoff{attempt: token} when is_reference(token),
          request.trigger
        )

      asset_id =
        cond do
          not play_for?(automatic, participant == request.caller_participant_id, mode) -> nil
          mode == :cue -> assets.connection_cue
          true -> Map.fetch!(assets.slots, slot)
        end

      if asset_id do
        identity =
          binding.identity |> Map.take([:tenant_id, :room_id, :incarnation_id]) |> Map.to_list()

        options =
          identity ++
            [
              owner: owner,
              episode_id: "#{scope.attempt_id}:#{participant}:#{mode}:#{episode}",
              participant_id: participant,
              connection_generation: scope.generation,
              attempt_id: scope.attempt_id,
              phase: mode,
              output_generation: scope.generation,
              sinks: Map.new(outputs, fn {id, connection} -> {id, connection.output} end),
              asset: Map.fetch!(assets.assets, asset_id),
              loop: mode == :wait
            ]

        case RoomCapabilitySupervisor.start_wait_audio(binding.identity.incarnation_id, options) do
          {:ok, player} ->
            if owner == self(), do: Process.monitor(player)
            {:cont, {:ok, Map.put(players, participant, player)}}

          error ->
            {:halt, error}
        end
      else
        {:cont, {:ok, players}}
      end
    end)
  end

  defp reconcile_waits(previous, connections, binding, scope, request, owner \\ self()) do
    outputs =
      connections
      |> output_connections()
      |> Enum.group_by(fn {_id, connection} -> connection.identity.participant_id end)

    # A participant may leave and rejoin between captures. Its former player
    # belongs to the departed outputs, even when the participant ID is unchanged.
    # Keep a cursor only when at least one of its previous outputs survives.
    retained =
      Map.filter(previous.waits, fn {participant, _player} ->
        Enum.any?(Map.get(outputs, participant, []), fn {id, connection} ->
          case Map.get(previous.connections, id) do
            %{output: output} -> output == connection.output
            nil -> false
          end
        end)
      end)

    removed = Map.drop(previous.waits, Map.keys(retained))

    with :ok <- retire_waits(removed, scope),
         :ok <-
           each(retained, fn {participant, player} ->
             sinks =
               Map.new(Map.fetch!(outputs, participant), fn {id, connection} ->
                 {id, connection.output}
               end)

             Player.reconcile(player, scope, sinks)
           end),
         added =
           Map.reject(connections, fn {_id, connection} ->
             Map.has_key?(retained, connection.identity.participant_id)
           end),
         {:ok, started} <- play(added, binding, scope, request, :wait, owner) do
      {:ok, Map.merge(retained, started)}
    end
  end

  defp retire_waits(players, scope) do
    monitors = Map.new(Map.values(players), &{Process.monitor(&1), &1})
    Enum.each(Map.values(players), &Player.stop/1)

    try do
      await_retired(monitors, scope)
    after
      Enum.each(Map.keys(monitors), &Process.demonitor(&1, [:flush]))
    end
  end

  defp await_retired(monitors, _scope) when map_size(monitors) == 0, do: :ok

  defp await_retired(monitors, scope) do
    receive do
      {:DOWN, reference, :process, _player, _reason} when is_map_key(monitors, reference) ->
        await_retired(Map.delete(monitors, reference), scope)
    after
      remaining(scope) -> {:error, :deadline_elapsed}
    end
  end

  defp stop_waits(players, scope) do
    Enum.each(Map.values(players), &Player.stop/1)
    await_players(players, :stopped, scope)
  end

  defp await_players(players, status, scope, collector \\ nil, inventory \\ nil)

  defp await_players(players, status, scope, collector, inventory) when is_map(players),
    do: await_players(Map.values(players), status, scope, collector, inventory)

  defp await_players([], _status, _scope, _collector, _inventory), do: :ok

  defp await_players(players, status, scope, collector, inventory) do
    receive do
      {:vxpipe_wait_playback, player, _episode, ^status} ->
        await_players(List.delete(players, player), status, scope, collector, inventory)

      {:vxpipe_wait_playback, player, _episode, {:failed, reason}} ->
        if player in players,
          do: playback_failure(reason, inventory, scope),
          else: await_players(players, status, scope, collector, inventory)

      {:DOWN, _monitor, :process, player, _reason} ->
        if player in players,
          do: playback_failure(:playback_unavailable, inventory, scope),
          else: await_players(players, status, scope, collector, inventory)

      {:vxpipe_readiness_changed, ^collector, _notification} ->
        with :ok <- validate_inventory(inventory, scope) do
          case Collector.snapshot(collector) do
            %{status: :ready} -> await_players(players, status, scope, collector, inventory)
            %{status: :failed, failure: failure} -> {:error, failure || :readiness_failed}
            %{status: :preparing} -> {:error, :readiness_lost}
          end
        end
    after
      cue_check_timeout(collector, scope) ->
        if collector && remaining(scope) > 0 do
          with :ok <- validate_inventory(inventory, scope),
               :ok <- Collector.refresh(collector),
               :ok <- await_ready(collector, scope, players, nil, inventory) do
            await_players(players, status, scope, collector, inventory)
          end
        else
          {:error, :deadline_elapsed}
        end
    end
  end

  defp playback_failure(reason, inventory, scope) do
    case validate_inventory(inventory, scope) do
      {:error, changed} when changed in [:stale_candidate, :room_changed] -> {:error, changed}
      _current -> {:error, reason}
    end
  end

  defp validate_inventory(nil, _scope), do: :ok

  defp validate_inventory({authority, inventory}, scope) do
    case remaining(scope) do
      0 -> {:error, :deadline_elapsed}
      timeout -> RoomInventory.validate(authority, inventory, timeout)
    end
  end

  defp cue_check_timeout(nil, scope), do: remaining(scope)

  defp cue_check_timeout(_collector, scope),
    do: min(remaining(scope), @readiness_check_interval_ms)

  defp output_connections(connections),
    do: Enum.reject(connections, fn {_id, binding} -> is_nil(binding.output) end)

  defp clear(connections) do
    each(output_connections(connections), fn {_id, binding} ->
      case OutputSink.clear(binding.output) do
        {:ok, _discarded} -> :ok
        error -> error
      end
    end)
  end

  defp each(items, callback) do
    Enum.reduce_while(items, :ok, fn item, :ok ->
      case callback.(item) do
        :ok -> {:cont, :ok}
        error -> {:halt, error}
      end
    end)
  end

  defp remaining(scope), do: max(scope.deadline_ms - System.monotonic_time(:millisecond), 0)
end
