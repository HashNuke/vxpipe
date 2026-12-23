defmodule Vxpipe.Artifacts.WriterTest do
  use ExUnit.Case, async: false

  alias Vxpipe.Artifacts.{
    Chunk,
    Handoff,
    TestMetadataWriter,
    TestObjectStore,
    Writer,
    Writers
  }

  test "long calls retain bounded listener evidence and count all duplicates" do
    alias Vxpipe.Artifacts.Writer.Progress

    progress =
      Enum.reduce(1..70, Progress.new(), fn n, progress ->
        frame = %{
          chunk(n, n * 960)
          | recording_selected_connection_id: "listener-#{n}",
            recording_duplicate_frames: 1
        }

        Progress.accept(progress, frame)
      end)

    assert progress.duplicate_frames == 70
    assert MapSet.size(progress.selected_connection_ids) == 64
    assert MapSet.member?(progress.selected_connection_ids, "listener-1")
  end

  test "singleton delivery without duplicates persists no listener sample" do
    alias Vxpipe.Artifacts.Writer.Progress

    progress =
      Progress.new()
      |> Progress.accept(%{
        chunk(0, 0)
        | recording_selected_connection_id: "listener-single",
          recording_duplicate_frames: 0
      })

    assert progress.duplicate_frames == 0
    assert MapSet.size(progress.selected_connection_ids) == 0
  end

  test "reports the room audio writer as a room readiness resource" do
    spec = %{
      tenant_id: "tenant-test",
      call_id: "call-test",
      room_id: "room-test",
      incarnation_id: "incarnation-test",
      artifact_id: "room-audio",
      object_key: "recordings/room.s16le",
      kind: :room_track,
      sample_rate: 48_000,
      channels: 1,
      sample_format: :s16le
    }

    assert {:ok, writer} =
             Writers.start_writer(
               source: self(),
               spec: spec,
               object_store: TestObjectStore,
               object_store_options: [observer: self()],
               maximum_pending_chunks: 2,
               drain_timeout_ms: 1_000
             )

    assert_receive {:test_object_store_opened, _task, _spec}
    assert {:ok, %{scope: :room}, :ready} = Writer.readiness(writer)
  end

  test "a supervised bounded writer drains accepted chunks after its source exits" do
    source = start_supervised!({Task, fn -> receive do: (:stop -> :ok) end})

    spec = %{
      tenant_id: "tenant-test",
      call_id: "call-test",
      room_id: "room-test",
      incarnation_id: "incarnation-test",
      artifact_id: "artifact-test",
      object_key: "tenant-test/call-test/full-mix.raw",
      kind: :full_mix,
      sample_rate: 48_000,
      channels: 1,
      sample_format: :s16le
    }

    options = [
      source: source,
      spec: spec,
      object_store: TestObjectStore,
      object_store_options: [observer: self()],
      maximum_pending_chunks: 2,
      drain_timeout_ms: 1_000,
      observer: self()
    ]

    assert {:ok, writer} = Writers.start_writer(options)
    writer_monitor = Process.monitor(writer)
    handoff = Writer.handoff(writer)

    assert_receive {:test_object_store_opened, _task, opened_spec}
    assert opened_spec.artifact_id == "artifact-test"

    first = chunk(0, 0)
    second = chunk(1, 960)
    rejected = chunk(2, 1_920)

    assert :ok = Handoff.offer(handoff, first)
    assert_receive {:test_object_store_write, first_task, first_ref, ^first}

    assert :ok = Handoff.offer(handoff, second)
    assert {:error, :full} = Handoff.offer(handoff, rejected)

    send(first_task, {:test_object_store_continue, first_ref})
    assert_receive {:test_object_store_write, second_task, second_ref, ^second}

    source_monitor = Process.monitor(source)
    send(source, :stop)
    assert_receive {:DOWN, ^source_monitor, :process, ^source, :normal}, 1_000
    assert_receive {:vxpipe_artifact_writer_draining, ^writer}

    assert {:error, :closed} = Handoff.offer(handoff, chunk(3, 2_880))

    send(second_task, {:test_object_store_continue, second_ref})

    assert_receive {:test_object_store_completed, _task, manifest}
    assert manifest.status == :incomplete
    assert manifest.accepted_chunks == 2
    assert manifest.rejected_chunks == 1
    assert manifest.sample_count == 1_920

    assert_receive {:vxpipe_artifact_writer_finished, ^writer, result}
    assert result.manifest == manifest
    assert result.artifact.object_key == spec.object_key
    assert_receive {:DOWN, ^writer_monitor, :process, ^writer, :normal}, 1_000
  end

  test "publishes terminal metadata asynchronously and retries outside the artifact writer" do
    source = start_supervised!({Task, fn -> receive do: (:stop -> :ok) end})

    options = [
      source: source,
      spec: specification("artifact-metadata"),
      object_store: TestObjectStore,
      object_store_options: [observer: self()],
      maximum_pending_chunks: 1,
      drain_timeout_ms: 1_000,
      observer: self(),
      metadata: [
        writer: {TestMetadataWriter, [observer: self()]},
        maximum_attempts: 2,
        retry_delay_ms: 0
      ]
    ]

    assert {:ok, writer} = Writers.start_writer(options)
    writer_monitor = Process.monitor(writer)
    handoff = Writer.handoff(writer)

    assert_receive {:test_object_store_opened, _task, _spec}
    first = chunk(0, 0)
    assert :ok = Handoff.offer(handoff, first)
    assert_receive {:test_object_store_write, write_task, write_ref, ^first}
    send(write_task, {:test_object_store_continue, write_ref})

    source_monitor = Process.monitor(source)
    send(source, :stop)
    assert_receive {:DOWN, ^source_monitor, :process, ^source, :normal}
    assert_receive {:test_object_store_completed, _task, manifest}
    assert_receive {:vxpipe_artifact_writer_finished, ^writer, result}
    assert result.manifest == manifest
    assert_receive {:DOWN, ^writer_monitor, :process, ^writer, :normal}

    assert_receive {:test_artifact_metadata_write, first_task, first_reference, ^result}
    send(first_task, {:test_artifact_metadata_result, first_reference, {:retry, :database_down}})

    assert_receive {:test_artifact_metadata_write, second_task, second_reference, ^result}
    send(second_task, {:test_artifact_metadata_result, second_reference, :ok})

    assert_receive {:vxpipe_artifact_metadata_published, _publisher, ^result, 2}
  end

  test "only an unused participant with confirmed multipart cleanup is marked idle" do
    for {abort, expected} <- [{:ok, :unused_track}, {{:error, :offline}, :completion_failed}] do
      source = start_supervised!({Task, fn -> receive do: (:stop -> :ok) end}, id: make_ref())

      spec =
        Map.merge(specification("idle"), %{
          kind: :participant_track,
          participant_id: "caller",
          connection_id: "phone",
          track_id: "audio",
          reconnection: 0
        })

      assert {:ok, writer} =
               Writers.start_writer(
                 source: source,
                 spec: spec,
                 object_store: Vxpipe.Artifacts.S3ObjectStore,
                 object_store_options: [
                   bucket: "recordings-test",
                   client: Vxpipe.Artifacts.TestS3Client,
                   client_options: [observer: self(), abort: abort]
                 ],
                 maximum_pending_chunks: 1,
                 drain_timeout_ms: 1000,
                 observer: self()
               )

      assert_receive {:test_s3_initiated, _, _}
      send(source, :stop)
      assert_receive {:test_s3_aborted, _, _, _}
      assert_receive {:vxpipe_artifact_writer_finished, ^writer, result}
      assert result.artifact == nil
      assert result.manifest.terminal_reason == expected
    end
  end

  test "publishes an incomplete manifest when object completion fails" do
    source = start_supervised!({Task, fn -> receive do: (:stop -> :ok) end})

    options = [
      source: source,
      spec: specification("artifact-completion-failed"),
      object_store: TestObjectStore,
      object_store_options: [observer: self(), complete: {:error, :storage_unavailable}],
      maximum_pending_chunks: 1,
      drain_timeout_ms: 1_000,
      observer: self(),
      metadata: [writer: {TestMetadataWriter, [observer: self()]}]
    ]

    assert {:ok, writer} = Writers.start_writer(options)
    writer_monitor = Process.monitor(writer)
    handoff = Writer.handoff(writer)

    assert_receive {:test_object_store_opened, _task, _spec}
    chunk = chunk(0, 0)
    assert :ok = Handoff.offer(handoff, chunk)
    assert_receive {:test_object_store_write, write_task, write_ref, ^chunk}
    send(write_task, {:test_object_store_continue, write_ref})

    source_monitor = Process.monitor(source)
    send(source, :stop)
    assert_receive {:DOWN, ^source_monitor, :process, ^source, :normal}
    assert_receive {:test_object_store_completed, _task, attempted_manifest}
    assert attempted_manifest.status == :complete

    assert_receive {:vxpipe_artifact_writer_finished, ^writer, result}
    assert result.artifact == nil
    assert result.manifest.status == :incomplete
    assert result.manifest.terminal_reason == :completion_failed
    assert result.manifest.accepted_chunks == 1
    assert result.manifest.sample_count == 960
    assert_receive {:DOWN, ^writer_monitor, :process, ^writer, :normal}

    assert_receive {:test_artifact_metadata_write, metadata_task, reference, ^result}
    send(metadata_task, {:test_artifact_metadata_result, reference, :ok})
    assert_receive {:vxpipe_artifact_metadata_published, _publisher, ^result, 1}
  end

  test "continues after an object worker crashes and drains after its source crashes" do
    source = start_supervised!({Task, fn -> receive do: (:stop -> :ok) end})
    spec = specification("artifact-worker-crashed")

    options = [
      source: source,
      spec: spec,
      object_store: TestObjectStore,
      object_store_options: [observer: self()],
      maximum_pending_chunks: 2,
      drain_timeout_ms: 1_000,
      observer: self()
    ]

    assert {:ok, writer} = Writers.start_writer(options)
    writer_monitor = Process.monitor(writer)
    handoff = Writer.handoff(writer)

    assert_receive {:test_object_store_opened, _task, _spec}
    first = chunk(0, 0)
    failed = chunk(1, 960)
    surviving = chunk(2, 1_920)

    assert :ok = Handoff.offer(handoff, first)
    assert_receive {:test_object_store_write, first_task, first_reference, ^first}
    send(first_task, {:test_object_store_continue, first_reference})

    assert :ok = Handoff.offer(handoff, failed)
    assert_receive {:test_object_store_write, failed_task, _failed_reference, ^failed}
    Process.exit(failed_task, :kill)

    assert :ok = Handoff.offer(handoff, surviving)
    assert_receive {:test_object_store_write, surviving_task, surviving_reference, ^surviving}
    send(surviving_task, {:test_object_store_continue, surviving_reference})

    source_monitor = Process.monitor(source)
    Process.exit(source, :kill)
    assert_receive {:DOWN, ^source_monitor, :process, ^source, :killed}
    assert_receive {:vxpipe_artifact_writer_draining, ^writer}

    assert_receive {:test_object_store_completed, _task, manifest}
    assert manifest.status == :incomplete
    assert manifest.terminal_reason == :killed
    assert manifest.accepted_chunks == 2
    assert manifest.rejected_chunks == 1
    assert manifest.sample_count == 1_920
    assert manifest.started_offset_samples == 0
    assert manifest.ended_offset_samples == 2_880
    assert manifest.gaps == [%{offset_samples: 960, sample_count: 960}]

    assert_receive {:vxpipe_artifact_writer_finished, ^writer, result}
    assert result.manifest == manifest
    assert result.artifact.object_key == spec.object_key
    assert_receive {:DOWN, ^writer_monitor, :process, ^writer, :normal}
  end

  defp chunk(sequence, offset_samples) do
    %Chunk{
      sequence: sequence,
      offset_samples: offset_samples,
      sample_count: 960,
      channels: 1,
      timestamp: offset_samples,
      policy_revision: 0,
      source_participant_ids: [],
      payload: :binary.copy(<<0, 0>>, 960)
    }
  end

  defp specification(artifact_id) do
    %{
      tenant_id: "tenant-test",
      call_id: "call-test",
      room_id: "room-test",
      incarnation_id: "incarnation-test",
      artifact_id: artifact_id,
      object_key: "tenant-test/call-test/#{artifact_id}.raw",
      kind: :full_mix,
      sample_rate: 48_000,
      channels: 1,
      sample_format: :s16le
    }
  end
end
