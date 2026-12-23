defmodule Vxpipe.Console.CallInspectionRecordingTest do
  use ExUnit.Case, async: true

  alias Vxpipe.Calls.{
    CallFact,
    CallHistory,
    CallSummary,
    PreparedCall,
    UsageReport,
    VariableSnapshotHistory
  }

  alias Vxpipe.CallEngine.ResolvedCallPlan
  alias Vxpipe.Console.{CallInspectionPresenter, CallInspectionResult}

  @tenant "tenantkey1234567"

  test "presents snapshotted requested recording as recorded" do
    result =
      result_with(facts_requested(true, true), [artifact("a1", 320, :complete)], plan(false))

    response = CallInspectionPresenter.present(result)

    assert response["call"]["recording"] == "recorded"
  end

  test "proven exclusions remain playable and actual capture loss takes priority" do
    [opened] = facts_requested(true, true)

    closed = %{
      opened
      | id: "fact-2",
        kind: :archive_stream_closed,
        sequence: 2,
        payload: %{"recording_excluded" => true}
    }

    track = %{
      artifact("a1", 320, :incomplete)
      | gaps: [%{"offset_samples" => 40, "sample_count" => 20}]
    }

    status = fn fact, audio ->
      result = result_with([opened, fact], [audio], plan(true))
      CallInspectionPresenter.present(result)["call"]["recording"]
    end

    assert status.(closed, track) == %{"status" => "recorded", "coverage" => "exclusions"}
    assert status.(%{closed | payload: %{}}, track) == "recorded"

    assert status.(closed, %{track | rejected_chunks: 1}) == %{
             "status" => "recorded",
             "coverage" => "incomplete"
           }

    failed = %{closed | payload: Map.put(closed.payload, "recording_capture_failed", true)}
    assert status.(failed, track) == %{"status" => "recorded", "coverage" => "incomplete"}
  end

  test "presents snapshotted opt-out as not_requested even when plan opts in" do
    result = result_with(facts_requested(false, true), [], plan(true))

    response = CallInspectionPresenter.present(result)

    assert response["call"]["recording"] == "not_requested"
  end

  test "presents storage_unconfigured as unavailable" do
    result = result_with(facts_requested(true, false), [], plan(true))

    response = CallInspectionPresenter.present(result)

    assert response["call"]["recording"] == "unavailable:storage_unconfigured"
  end

  test "presents missing recording as unavailable when requested but absent" do
    result = result_with(facts_requested(true, true), [], plan(true))

    response = CallInspectionPresenter.present(result)

    assert response["call"]["recording"] == "unavailable:missing_recording"
  end

  test "old rows without snapshot fall back to plan" do
    result = result_with([legacy_room_opened()], [], plan(false))

    assert CallInspectionPresenter.present(result)["call"]["recording"] == "not_requested"
  end

  test "inherited old audio with readable evidence is recorded" do
    result =
      result_with([legacy_room_opened()], [artifact("a1", 100, :complete)], plan(:inherit))

    assert CallInspectionPresenter.present(result)["call"]["recording"] == "recorded"
  end

  test "explicitly prohibited old audio stays unavailable" do
    result =
      result_with([legacy_room_opened()], [artifact("a1", 100, :complete)], plan(false))

    assert CallInspectionPresenter.present(result)["call"]["recording"] ==
             "unavailable:prohibited_audio_present"
  end

  test "only spoken turns with participant audio get recording-relative offsets" do
    opening = room_opened(%{"requested" => true, "configured" => true})

    event = fn {kind, turn, second, payload}, i ->
      %{
        opening
        | id: "fact-#{i}",
          sequence: i,
          kind: kind,
          participant_id: "caller-runtime",
          occurred_at: DateTime.add(opening.occurred_at, second),
          correlation_id: turn,
          payload: payload
      }
    end

    facts =
      Enum.with_index(
        [
          {:participant_turn_started, "in", 3, %{"modality" => "audio"}},
          {:accepted_input, "in", 4, %{"text" => "Hello"}},
          {:agent_output_generated, "out", 4, %{"text" => "Hi"}},
          {:agent_output_delivery_started, "out", 5, %{}},
          {:participant_turn_started, "text", 6, %{"modality" => "text"}},
          {:accepted_input, "text", 6, %{"text" => "Typed"}},
          {:participant_turn_started, "gap", 7, %{"modality" => "audio"}},
          {:accepted_input, "gap", 8, %{"text" => "Unrecorded"}}
        ],
        2
      )
      |> Enum.map(fn {entry, i} -> event.(entry, i) end)

    track = %{
      artifact("audio", 112_000, :complete)
      | started_offset_samples: 32_000,
        ended_offset_samples: 160_000,
        gaps: [%{"offset_samples" => 112_000, "sample_count" => 16_000}]
    }

    result = result_with([opening | facts], [track], plan(true))
    entries = CallInspectionPresenter.present(result)["timeline"]

    assert for(
             %{"kind" => "message", "value" => v} <- entries,
             into: %{},
             do: {v["text"], v["recording_offset_ms"]}
           ) ==
             %{"Hello" => 1000, "Hi" => 3000, "Typed" => nil, "Unrecorded" => nil}
  end

  test "each sentence seeks its own delivery even when other text shares the turn" do
    opening = room_opened(%{"requested" => true, "configured" => true})

    entries = [
      {"a", :agent_output_generated, %{"text" => "One"}},
      {"b", :agent_output_generated, %{"text" => "Two"}},
      {"c", :agent_output_generated, %{"text" => "Skipped"}},
      {"first", :agent_output_delivery_started, %{"output_id" => "a"}},
      {"second", :agent_output_delivery_started, %{"output_id" => "b"}}
    ]

    facts =
      Enum.with_index(entries, 2)
      |> Enum.map(fn {{id, kind, payload}, i} ->
        %{
          opening
          | id: id,
            sequence: i,
            kind: kind,
            occurred_at: DateTime.add(opening.occurred_at, i),
            participant_id: "caller-runtime",
            correlation_id: "shared",
            payload: payload
        }
      end)

    result = result_with([opening | facts], [artifact("audio", 160_000, :complete)], plan(true))
    entries = CallInspectionPresenter.present(result)["timeline"]

    assert for(%{"kind" => "message", "value" => v} <- entries, do: v["recording_offset_ms"]) == [
             5000,
             6000,
             nil
           ]
  end

  test "a second spoken sentence seeks to the first recorded frame after its pause" do
    assert second_offset(52_646) == 52_600
    assert second_offset(52_640) == 52_600
    assert second_offset(52_639) == nil
    assert second_offset(52_680) == 52_620
  end

  test "a gap has no shortcut across turns, policy changes or unrelated speech" do
    assert second_offset(52_646, first_turn: "other") == nil
    assert second_offset(52_646, first_revision: 4) == nil
    assert second_offset(52_646, first_activation: "another") == nil
    assert second_offset(52_646, first_connection: "other") == nil
    assert second_offset(52_646, first_started: "other") == nil
    assert second_offset(52_646, first_finish: 52_600) == nil
    assert second_offset(52_646, first_revision: nil) == nil
    assert second_offset(52_646, second_revision: 6) == nil
    assert second_offset(52_646, finish: 52_660) == nil
    assert second_offset(52_646, delivered: "first") == nil
    assert second_offset(52_646, reconnection: 1) == nil
  end

  defp second_offset(start, options \\ []) do
    opening = room_opened(%{"requested" => true, "configured" => true})

    first = %{
      opening
      | correlation_id: Keyword.get(options, :first_turn, "turn"),
        connection_id: Keyword.get(options, :first_connection, "listener"),
        activation_id: Keyword.get(options, :first_activation, "membership"),
        source_policy: %{"media_policy_revision" => Keyword.get(options, :first_revision, 5)}
    }

    second = %{
      opening
      | correlation_id: "turn",
        activation_id: "membership",
        connection_id: "listener",
        source_policy: %{"media_policy_revision" => 5}
    }

    finish = %{
      second
      | source_policy: %{"media_policy_revision" => Keyword.get(options, :second_revision, 5)}
    }

    facts =
      [
        {first, "first", :agent_output_generated, 48_440,
         %{"text" => "Your renewal is in June."}},
        {second, "second", :agent_output_generated, 48_440, %{"text" => "Anything else?"}},
        {first, "start1", :agent_output_delivery_started, 48_590,
         %{"output_id" => Keyword.get(options, :first_started, "first")}},
        {first, "end1", :agent_output_delivered, Keyword.get(options, :first_finish, 52_511),
         %{"output_id" => "first"}},
        {second, "start2", :agent_output_delivery_started, start, %{"output_id" => "second"}},
        {finish, "end2", :agent_output_delivered, Keyword.get(options, :finish, 54_146),
         %{"output_id" => Keyword.get(options, :delivered, "second")}}
      ]
      |> Enum.with_index(2)
      |> Enum.map(fn {{fact, id, kind, ms, payload}, i} ->
        %{
          fact
          | id: id,
            sequence: i,
            kind: kind,
            participant_id: "caller-runtime",
            occurred_at: DateTime.add(opening.occurred_at, ms, :millisecond),
            payload: payload
        }
      end)

    room = %{
      artifact("room", 9_280, :complete)
      | kind: :room_track,
        participant_id: nil,
        started_offset_samples: 960,
        ended_offset_samples: 10_240
    }

    speaker = %{
      artifact("agent", 86_720, :incomplete)
      | started_offset_samples: 777_600,
        ended_offset_samples: 866_240,
        reconnection: Keyword.get(options, :reconnection, 0),
        gaps: [%{"offset_samples" => 840_640, "sample_count" => 1_920}]
    }

    result = result_with([opening | facts], [room, speaker], plan(true))
    lines = CallInspectionPresenter.present(result)["timeline"]
    [%{"value" => _}, %{"value" => question}] = Enum.filter(lines, &(&1["kind"] == "message"))
    question["recording_offset_ms"]
  end

  test "a spoken greeting can start just before its first recorded frame" do
    for rate <- [16_000, 48_000] do
      assert greeting_offset(rate, 880, 4_102) == 340
      assert greeting_offset(rate, 885, 4_102) == 340
      assert greeting_offset(rate, 900, 4_102) == 340
      assert greeting_offset(rate, 915, 4_102) == 355
    end
  end

  test "the first frame cannot stand in for missing, unrelated or excluded speech" do
    assert greeting_offset(16_000, 879, 4_102) == nil
    assert greeting_offset(16_000, 885, 899) == nil
    assert greeting_offset(16_000, 885, 900) == nil
    assert greeting_offset(16_000, 885, 4_102, gap_start: 900) == nil
    assert greeting_offset(16_000, 885, 4_102, output: "other") == nil
    assert greeting_offset(16_000, 885, 4_102, speaker: "other") == nil
    assert greeting_offset(16_000, 885, 4_102, reconnection: 1) == nil
    assert greeting_offset(16_000, 885, 4_102, spoken: false) == nil
    assert greeting_offset(16_000, 1_085, 4_102) == nil
  end

  defp greeting_offset(rate, start, finish, options \\ []) do
    opened = room_opened(%{"requested" => true, "configured" => true})
    speaker = "caller-runtime"

    facts =
      [
        {:agent_output_generated, speaker, 847,
         %{"text" => "Welcome", "will_be_spoken" => Keyword.get(options, :spoken, true)}},
        {:agent_output_delivery_started, speaker, start, %{"output_id" => "output-2"}},
        {:agent_output_delivered, Keyword.get(options, :speaker, speaker), finish,
         %{"output_id" => Keyword.get(options, :output, "output-2")}}
      ]
      |> Enum.with_index(2)
      |> Enum.map(fn {{kind, participant, ms, payload}, i} ->
        %{
          opened
          | id: "output-#{i}",
            sequence: i,
            kind: kind,
            participant_id: participant,
            correlation_id: "greeting",
            occurred_at: DateTime.add(opened.occurred_at, ms, :millisecond),
            payload: payload
        }
      end)

    room = %{
      artifact("room", div(rate * 260, 1000), :complete)
      | kind: :room_track,
        participant_id: nil,
        sample_rate: rate,
        started_offset_samples: div(rate * 560, 1000),
        ended_offset_samples: div(rate * 820, 1000)
    }

    agent = %{
      artifact("agent", 3 * rate, :complete)
      | sample_rate: rate,
        reconnection: Keyword.get(options, :reconnection, 0),
        started_offset_samples: div(rate * 900, 1000),
        ended_offset_samples: 4 * rate,
        gaps: [
          %{
            "offset_samples" => div(rate * Keyword.get(options, :gap_start, 1_000), 1_000),
            "sample_count" => div(rate, 10)
          }
        ]
    }

    result = result_with([opened | facts], [room, agent], plan(true))
    entries = CallInspectionPresenter.present(result)["timeline"]
    [%{"value" => message}] = Enum.filter(entries, &(&1["kind"] == "message"))
    message["recording_offset_ms"]
  end

  test "native output seeks to the first recorded frame within its completed turn" do
    assert native_offset(872, 1_500, "turn") == 900
    assert native_offset(851, 1_500, "turn") == 900
    assert native_offset(839, 1_500, "turn") == nil
    assert native_offset(872, 1_500, "turn", reconnect: 1) == nil
    assert native_offset(872, 1_500, "turn", changed: true) == nil
    assert native_offset(950, 950, "turn") == 950
    assert native_offset(1_190, 1_500, "turn") == 1_200
    assert native_offset(1_190, 1_200, "turn") == nil
    assert native_offset(1_190, 1_500, "other") == nil
    assert native_offset(1_020, 1_500, "turn") == nil
  end

  defp native_offset(start, finish, end_turn, options \\ []) do
    opened = room_opened(%{"requested" => true, "configured" => true})

    facts =
      [
        {:agent_output_delivery_started, start, "turn", %{}},
        {:agent_output_generated, finish, "turn",
         %{"text" => "Welcome", "will_be_spoken" => true}},
        {:agent_turn_completed, finish, end_turn, %{"outcome" => "completed"}}
      ]
      |> Enum.with_index(2)
      |> Enum.map(fn {{kind, at, turn, payload}, i} ->
        %{
          opened
          | id: "output-#{i}",
            sequence: i,
            kind: kind,
            participant_id: "caller-runtime",
            activation_id: "desk",
            connection_id: "conn-1",
            command_id: "audio",
            source_policy: %{
              "media_policy_revision" =>
                if(i == 4 and Keyword.get(options, :changed, false), do: 2, else: 1)
            },
            correlation_id: turn,
            occurred_at: DateTime.add(opened.occurred_at, at, :millisecond),
            payload: payload
        }
      end)

    room = %{artifact("room", 16_000, :complete) | kind: :room_track, participant_id: nil}

    agent = %{
      artifact("agent", 32_000, :incomplete)
      | reconnection: Keyword.get(options, :reconnect, 0),
        started_offset_samples: 14_400,
        ended_offset_samples: 48_000,
        gaps: [%{"offset_samples" => 16_000, "sample_count" => 3_200}]
    }

    result = result_with([opened | facts], [room, agent], plan(true))
    [{"Welcome", offset}] = messages(CallInspectionPresenter.present(result)["timeline"])
    offset
  end

  test "native caller finals become messages with authorized track offsets" do
    {_, timeline} = presentation(List.duplicate(:final_only, 8))
    assert messages(timeline) == for(i <- 1..8, do: {"Line #{i}", i * 2_000})
  end

  test "one message per audio turn prefers accepted text when both facts exist" do
    pattern =
      List.duplicate(:final_only, 3) ++ List.duplicate(:both, 4) ++ [:final_only, :final_only]

    {_, timeline} = presentation(pattern)

    expected =
      for i <- 1..9 do
        text = if i in 4..7, do: "Accepted #{i}", else: "Line #{i}"
        {text, i * 2_000}
      end

    assert messages(timeline) == expected
  end

  test "stripped or unfinished finals do not create messages" do
    for mode <- [:stripped, :denied, :unfinished] do
      {_, timeline} = presentation([mode])
      assert messages(timeline) == []
    end
  end

  test "conflicting revisions on two finals cannot supply a message" do
    {history, _} = presentation([:final_only])
    [opened, start, first, finish] = history.facts

    final = fn id, revision ->
      %{
        first
        | id: id,
          sequence: revision + 2,
          source_policy: %{"save_transcripts" => true, "media_policy_revision" => revision}
      }
    end

    facts = [opened, start, final.("first", 1), final.("second", 2), %{finish | sequence: 5}]
    result = result_with(facts, [], plan(true))
    assert messages(CallInspectionPresenter.present(result)["timeline"]) == []
  end

  defp messages(timeline) do
    for %{"kind" => "message", "value" => v} <- timeline,
        do: {v["text"], v["recording_offset_ms"]}
  end

  defp presentation(pattern) do
    opened = room_opened(%{"requested" => true, "configured" => true})

    facts =
      pattern
      |> Enum.with_index(1)
      |> Enum.flat_map(fn {mode, i} ->
        start = i * 2_000
        words = %{"text" => "Line #{i}", "final" => true, "provider_turn_index" => i - 1}

        signal =
          case mode do
            :accepted_only ->
              {:accepted_input, %{"content" => words["text"], "modality" => "audio"}}

            :stripped ->
              {:participant_transcription_final, Map.delete(words, "text")}

            _ ->
              {:participant_transcription_final, words}
          end

        messages =
          if mode == :both,
            do: [{:accepted_input, %{"content" => "Accepted #{i}", "modality" => "audio"}}],
            else: []

        [
          {:participant_turn_started, %{"modality" => "audio"}},
          signal,
          {:participant_turn_completed, %{}}
        ]
        |> Kernel.++(messages)
        |> Enum.with_index()
        |> Enum.map(fn {{kind, payload}, order} ->
          %{
            opened
            | kind: kind,
              participant_id: "caller-runtime",
              connection_id: "conn-1",
              command_id: "command-#{i}",
              correlation_id: "turn-#{i}",
              occurred_at: DateTime.add(opened.occurred_at, start + order * 100, :millisecond),
              source_policy: %{"save_transcripts" => mode not in [:stripped, :denied]},
              payload: payload
          }
        end)
      end)
      |> Enum.reject(&(&1.kind == :participant_turn_completed and :unfinished in pattern))
      |> Enum.with_index(2)
      |> Enum.map(fn {fact, i} -> %{fact | id: "fact-#{i}", sequence: i} end)

    for %{kind: :accepted_input, payload: payload} <- facts do
      assert %{"content" => text, "modality" => "audio"} = payload
      assert is_binary(text)
    end

    result = result_with([opened | facts], [artifact("caller", 320_000, :complete)], plan(true))
    {result.history, CallInspectionPresenter.present(result)["timeline"]}
  end

  defp result_with(facts, artifacts, resolved_plan) do
    history = CallHistory.new(facts, %VariableSnapshotHistory{snapshots: [], latest: nil})

    %CallInspectionResult{
      call: %CallSummary{
        id: "call-public-id",
        tenant_key: @tenant,
        flow_id: "spec",
        flow_revision: 1,
        state: :ended,
        created_at: ~U[2026-09-16 09:00:00Z],
        started_at: ~U[2026-09-16 09:00:01Z],
        ended_at: ~U[2026-09-16 09:01:00Z],
        terminal_reason: :completed,
        latest_variable_revision: 0
      },
      prepared_call: %PreparedCall{
        id: "call-public-id",
        tenant_key: @tenant,
        flow_id: "spec",
        flow_revision: 1,
        schema_version: "20260915.01",
        participant_routes: %{},
        entry_caller: "caller",
        entry_receiver: "assistant",
        initial_variables: %{},
        plan: resolved_plan,
        plan_digest: <<0>>,
        state: :ended,
        room_id: "room-public-id",
        created_at: ~U[2026-09-16 09:00:00Z],
        started_at: ~U[2026-09-16 09:00:01Z],
        ended_at: ~U[2026-09-16 09:01:00Z],
        incarnation_id: "incarnation-public-id",
        terminal_reason: :completed
      },
      history: history,
      usage: {:available, %UsageReport{amounts: [], totals: []}},
      artifacts: artifacts
    }
  end

  defp plan(record_audio) do
    %ResolvedCallPlan{
      flow_id: "spec",
      flow_revision: 1,
      schema_version: "20260915.01",
      tenant_id: @tenant,
      actor_id: "actor",
      call_id: "call-public-id",
      room_id: "room-public-id",
      transport: :web,
      entry_caller: "caller",
      entry_receiver: "assistant",
      media_policy: %{record_audio: record_audio},
      participants: %{},
      transfer_policy: nil,
      call_variables: nil,
      tool_visibility: nil,
      max_duration_ms: 120_000
    }
  end

  defp facts_requested(requested, configured) do
    [room_opened(%{"requested" => requested, "configured" => configured})]
  end

  defp room_opened(recording) do
    {:ok, fact} =
      CallFact.new(
        id: "fact-1",
        kind: :room_opened,
        sequence: 1,
        tenant_key: @tenant,
        call_id: "call-public-id",
        room_id: "room-public-id",
        incarnation_id: "incarnation-public-id",
        occurred_at: ~U[2026-09-16 09:00:00Z],
        source_policy: %{"revision" => 0},
        payload: %{"recording" => recording}
      )

    fact
  end

  defp legacy_room_opened do
    {:ok, fact} =
      CallFact.new(
        id: "fact-1",
        kind: :room_opened,
        sequence: 1,
        tenant_key: @tenant,
        call_id: "call-public-id",
        room_id: "room-public-id",
        incarnation_id: "incarnation-public-id",
        occurred_at: ~U[2026-09-16 09:00:00Z],
        source_policy: %{"revision" => 0},
        payload: %{}
      )

    fact
  end

  defp artifact(id, sample_count, status) do
    {:ok, artifact} =
      Vxpipe.Calls.CallArtifact.new(
        id: id,
        tenant_key: @tenant,
        call_id: "call-public-id",
        room_id: "room-public-id",
        incarnation_id: "incarnation-public-id",
        kind: :participant_track,
        participant_id: "caller-runtime",
        connection_id: "conn-1",
        track_id: "track-1",
        object_key: "calls/test/#{id}.s16le",
        object_reference: %{"object_key" => "calls/test/#{id}.s16le"},
        sample_rate: 16_000,
        channels: 1,
        sample_format: :s16le,
        started_offset_samples: 0,
        ended_offset_samples: max(sample_count, 1),
        sample_count: sample_count,
        accepted_chunks: 1,
        rejected_chunks: 0,
        gaps: [],
        status: status,
        terminal_reason: "normal"
      )

    artifact
  end
end
