defmodule Vxpipe.Gateway.Probe.Evidence do
  @moduledoc "Small, read-only view of the granted caller and reply, never a room export."

  alias Vxpipe.CallEngine.Archive.MessagePayload
  alias Vxpipe.CallEngine.Diagnostics.ProbeCapture
  alias Vxpipe.Calls

  @events [
    :participant_transcription_final,
    :accepted_input,
    :agent_output_generated,
    :agent_output_delivered,
    :agent_turn_interrupted,
    :agent_turn_failed,
    :tool_call_started,
    :tool_call_completed,
    :tool_call_failed,
    :tool_call_cancelled
  ]
  @capture_missing %{status: "unavailable", stages: []}

  def open(scope, ttl_ms) do
    input = Map.merge(scope, %{owner: self(), ttl_ms: ttl_ms})

    case safely(fn -> ProbeCapture.open(input) end) do
      {:ok, handle} -> handle
      _ -> nil
    end
  end

  def finish(nil), do: :ok
  def finish(handle), do: safely(fn -> ProbeCapture.finish(handle) end)
  def close(nil), do: :ok
  def close(handle), do: safely(fn -> ProbeCapture.close(handle) end)

  def report(state, read \\ &ProbeCapture.evidence/2) do
    scope = state.scope
    # Look up the leg without copying any clips. A media policy barrier or
    # private handoff can revoke the capture while we wait for the archives.
    {leg, preview} = capture(state.capture, false, read)
    connection = Map.get(scope, :connection_id, leg)
    quality = quality(state, connection)
    latency = latency(state, connection)

    {inspection, capture} =
      if preview != @capture_missing and leg == connection do
        timeline = timeline(state, connection)
        {timeline, authorized_capture(state, connection, read)}
      else
        {nil, @capture_missing}
      end

    withdrawn = state.phase in [:running, :ended] and capture == @capture_missing
    inspection = if withdrawn, do: nil, else: inspection

    %{
      call_id: scope.call_id,
      state: state.phase,
      revision: state.profile["revision"],
      recording: scope.recording and not withdrawn,
      transcription: true,
      audio_quality: quality,
      evidence: capture,
      latency: latency,
      timeline: inspection,
      coverage: %{
        capture: capture.status,
        audio_quality: status(quality),
        latency: status(latency),
        timeline: status(inspection)
      }
    }
  end

  defp status(nil), do: "unavailable"
  defp status([]), do: "pending"
  defp status(_), do: "observed"

  defp authorized_capture(state, connection, read) do
    case capture(state.capture, state.scope.recording, read) do
      {^connection, result} -> result
      _ -> @capture_missing
    end
  end

  defp capture(nil, _, _), do: {nil, @capture_missing}

  defp capture(handle, recording, read) do
    case safely(fn -> read.(handle, recording: recording) end) do
      {:ok, %{connection_id: id} = result} -> {id, Map.delete(result, :connection_id)}
      _ -> {nil, @capture_missing}
    end
  end

  defp quality(state, connection) do
    scope = state.scope

    case safely(fn -> Calls.fetch_audio_quality(state.actor, scope.call_id, state.options) end) do
      {:ok, %{streams: streams}} ->
        caller = Enum.filter(streams, &(&1.participant_id == scope.participant_id))

        case {connection, Enum.uniq_by(caller, & &1.leg_id)} do
          {nil, [_]} -> caller
          {nil, _} -> []
          {leg, _} -> Enum.filter(caller, &(&1.leg_id == leg))
        end

      _ ->
        nil
    end
  end

  defp latency(_state, nil), do: nil

  defp latency(state, connection) do
    scope = state.scope

    case safely(fn -> Calls.fetch_latency_report(state.actor, scope.call_id, state.options) end) do
      {:ok, %{entries: entries}} ->
        entries
        |> Enum.filter(fn %{run: run} ->
          run.tenant_key == scope.tenant_key and run.call_id == scope.call_id and
            run.incarnation_id == scope.incarnation_id and run.room_id == scope.room_id and
            run.participant_id == scope.participant_id and run.connection_id == connection
        end)
        |> Enum.take(2)
        |> Enum.map(fn %{run: run, coverage: coverage} ->
          coverage
          |> Map.take([:status, :reasons, :observed_turns, :pending_turns, :dropped_audio_frames])
          |> Map.put(:turns, turns(state, run))
        end)

      _ ->
        nil
    end
  end

  defp turns(state, run) do
    opts = Keyword.put(state.options, :limit, 16)

    case safely(fn ->
           Calls.fetch_latency_turns(state.actor, state.scope.call_id, run.id, opts)
         end) do
      {:ok, page} ->
        for turn <- page.entries,
            turn.run_id == run.id and turn.clock_id == run.clock_id and
              turn.source_epoch == run.source_epoch do
          Map.take(turn, [:durations_us, :metric_reasons, :quality, :uncertainty_us])
        end

      _ ->
        nil
    end
  end

  defp timeline(%{phase: phase, scope: %{incarnation_id: _}} = state, connection)
       when phase in [:running, :ended] do
    scope = state.scope
    operation = if phase == :ended, do: :inspect_call, else: :inspect_live_call
    opts = Keyword.put(state.options, :limit, 64)

    with {:ok, snapshot} <-
           safely(fn -> apply(Calls, operation, [state.actor, scope.call_id, opts]) end),
         true <- Map.get(snapshot, :incarnation_id, scope.incarnation_id) == scope.incarnation_id do
      speakers = [scope.participant_id | scope.agent_ids]

      snapshot.timeline
      |> Enum.filter(fn entry ->
        entry.kind in @events and
          dialogue?(
            entry.participant_id in speakers,
            entry.source_participant_id in [nil | speakers],
            entry.connection_id in [nil, connection]
          )
      end)
      |> Enum.take(64)
      |> Enum.map(&event(&1, scope))
    else
      _ -> nil
    end
  end

  defp timeline(_, _), do: nil

  @doc false
  def dialogue?(speaker, source, leg), do: speaker and source and leg

  defp event(entry, scope) do
    base = %{
      kind: entry.kind,
      source: entry.source,
      speaker: if(entry.participant_id == scope.participant_id, do: "caller", else: "agent"),
      at: DateTime.to_iso8601(entry.occurred_at)
    }

    case MessagePayload.project(entry.kind, entry.payload, entry.participant_id) do
      %{text: text} when byte_size(text) <= 4096 -> Map.put(base, :text, text)
      _ -> base
    end
  end

  defp safely(fun) do
    fun.()
  rescue
    _ -> :unavailable
  catch
    :exit, _ -> :unavailable
  end
end
