defmodule Vxpipe.Gateway.Probe.EvidenceTest do
  use ExUnit.Case, async: true

  alias Vxpipe.Calls.{LatencyRun, Principal}
  alias Vxpipe.Gateway.Probe.Evidence

  @scope %{
    tenant_key: "tenant",
    call_id: "call",
    room_id: "room",
    incarnation_id: "inc",
    participant_id: "caller",
    connection_id: "leg",
    recording: false,
    agent_ids: ["agent"]
  }

  test "latency keeps only the granted leg, epoch and clock with no provider data" do
    state = %{
      scope: @scope,
      phase: :running,
      capture: nil,
      profile: %{"revision" => 1},
      actor: %Principal{api_key_id: "id", scopes: MapSet.new([:calls]), tenant_key: "tenant"},
      options: [latency_repository: {__MODULE__, self()}]
    }

    report = Evidence.report(state)

    assert [%{status: :complete, turns: [%{durations_us: %{speech_end_to_first_audio: 800_000}}]}] =
             report.latency

    assert_received {:turns, "allowed"}
    refute_received {:turns, "other"}
    refute JSON.encode!(report) =~ "private"
    assert report.coverage.capture == "unavailable"
  end

  test "an agent reply associated with staff is never projected as caller dialogue" do
    report =
      Evidence.report(%{archived_state() | capture: :handle}, fn :handle, _ ->
        {:ok, %{status: "finished", connection_id: "leg", stages: []}}
      end)

    assert [%{text: "approved reply"}] = report.timeline
  end

  test "an unavailable policy watcher cannot authorize an archived timeline" do
    result = Evidence.report(%{archived_state() | scope: %{@scope | recording: true}})
    assert result.coverage.timeline == "unavailable"
    refute result.recording
    refute_received :archive_read
  end

  test "withdrawn media permission during history retrieval prevents returning earlier clips" do
    state = %{archived_state() | capture: :handle, scope: %{@scope | recording: true}}

    read = fn :handle, options ->
      receive do
        :archive_read -> {:error, :capture_unavailable}
      after
        0 ->
          windows = if options[:recording], do: ["private-window"], else: []
          {:ok, %{status: "active", connection_id: "leg", stages: [%{windows: windows}]}}
      end
    end

    result = Evidence.report(state, read)
    assert result.coverage.capture == "unavailable"
    refute result.recording
    assert is_nil(result.timeline)
    refute JSON.encode!(result) =~ "private"
  end

  defp archived_state do
    %{
      scope: @scope,
      phase: :ended,
      capture: nil,
      profile: %{"revision" => 1},
      actor: %Principal{api_key_id: "id", scopes: MapSet.new([:calls]), tenant_key: "tenant"},
      options: [inspection_repository: {__MODULE__, self()}]
    }
  end

  def fetch_call(_, "tenant", "call"), do: {:ok, %{latest_variable_revision: 0}}
  def fetch_archive_status(_, "tenant", "call"), do: {:ok, :complete}

  def list_history_records(pid, "tenant", "call", _, _) do
    send(pid, :archive_read)

    sample =
      struct(Vxpipe.Calls.CallFact,
        id: "agent-out",
        kind: :agent_output_generated,
        sequence: 1,
        occurred_at: DateTime.utc_now(),
        participant_id: "agent",
        source_participant_id: "caller",
        connection_id: nil,
        payload: %{"text" => "approved reply"}
      )

    staff = %{
      sample
      | id: "staff",
        sequence: 2,
        source_participant_id: "staff",
        payload: %{"text" => "private briefing"}
    }

    {:ok, [staff, sample]}
  end

  def list_runs(_, "tenant", "call", _, _) do
    run =
      struct(
        LatencyRun,
        Map.merge(@scope, %{
          id: "allowed",
          source_epoch: "e",
          clock_id: "clock",
          counts: %{observed_turns: 1, dropped_audio_frames: 0, unmatched_provider_events: 0},
          state: :closed,
          heartbeat_at: DateTime.utc_now(),
          reasons: []
        })
      )

    other = %{run | id: "other", connection_id: "staff"}
    entries = Enum.map([run, other], &%{run: &1, stored_turns: 1})
    {:ok, %{entries: entries, next_cursor: nil}}
  end

  def summarize(_, _, _), do: {:ok, %{}}
  def fetch_run(_, _, _, _), do: {:ok, %{}}

  def list_turns(pid, "tenant", "call", id, _, _) do
    send(pid, {:turns, id})

    turn = %{
      run_id: id,
      clock_id: "clock",
      source_epoch: "e",
      provider_turn_id: "private",
      durations_us: %{speech_end_to_first_audio: 800_000}
    }

    {:ok, [turn, %{turn | clock_id: "stale"}, %{turn | source_epoch: "stale"}]}
  end
end
