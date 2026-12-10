defmodule Vxpipe.Gateway.Media.RoomAudioIngressTest do
  use ExUnit.Case, async: true

  alias Vxpipe.CallEngine.Media.AudioFrame
  alias Vxpipe.CallEngine.Media.NormalizedFrame
  alias Vxpipe.CallEngine.MediaPolicy.{Effective, Snapshot}
  alias Vxpipe.Gateway.Media.{PCMFrame, RoomAudioIngress}
  alias Vxpipe.Gateway.WebRTC.ConnectionPeerSupervisor

  test "readiness pins the initialized normalizer and only its relevant policy interval" do
    ingress = start_ingress(attachment(self(), nil), register?: false)
    assert_receive {:test_room_audio_pipeline_started, first_id, first_pipeline}
    assert {:ok, _pending, :preparing} = RoomAudioIngress.readiness(ingress)
    send(ingress, {:vxpipe_audio_pipeline_ready, first_id})
    assert {:ok, _pending, :preparing} = RoomAudioIngress.readiness(ingress)
    assert :ok = Vxpipe.CallEngine.MediaPolicy.Enforcer.apply(ingress, snapshot(4), 1_000)
    assert {:ok, _pending, :preparing} = RoomAudioIngress.readiness(ingress)
    Vxpipe.Gateway.TestRoomAudioPipeline.set_status(first_pipeline, :ready)
    assert {:ok, resource, :ready} = RoomAudioIngress.readiness(ingress)
    assert resource.instance == ingress
    assert resource.scope == {:participant, "part-human"}
    assert resource.kind == :room_audio_ingress
    assert resource.policy_interval == 4

    unrelated = put_in(snapshot(5).effective.transcript_routes, %{})
    assert :ok = Vxpipe.CallEngine.MediaPolicy.Enforcer.apply(ingress, unrelated, 1_000)
    assert {:ok, ^resource, :ready} = RoomAudioIngress.readiness(ingress)
    refute_receive {:test_room_audio_pipeline_started, _id, _pipeline}

    tasks = start_supervised!({Task.Supervisor, name: {:global, {__MODULE__, make_ref()}}})
    changed = put_in(snapshot(6).effective.audio_routes, %{})

    update =
      Task.Supervisor.async_nolink(tasks, fn ->
        Vxpipe.CallEngine.MediaPolicy.Enforcer.apply(ingress, changed, 1_000)
      end)

    assert_receive {:test_room_audio_pipeline_started, next_id, next_pipeline}
    send(ingress, {:vxpipe_audio_pipeline_ready, first_id})
    assert {:ok, replacement, :preparing} = RoomAudioIngress.readiness(ingress)
    refute replacement.generation == resource.generation
    refute replacement.configuration == resource.configuration
    send(ingress, {:vxpipe_audio_pipeline_ready, next_id})
    assert :ok = Task.await(update)
    assert {:ok, ^replacement, :preparing} = RoomAudioIngress.readiness(ingress)
    Vxpipe.Gateway.TestRoomAudioPipeline.set_status(next_pipeline, :ready)
    assert {:ok, ^replacement, :ready} = RoomAudioIngress.readiness(ingress)
  end

  for {transport, pipeline, codec, rate, channels} <- [
        {:webrtc, Vxpipe.Gateway.WebRTC.AudioPipeline, :opus, 48_000, 2},
        {:telnyx, Vxpipe.Providers.Telnyx.AudioIngressPipeline, :opus, 16_000, 1},
        {:twilio, Vxpipe.Providers.Twilio.AudioIngressPipeline, :pcmu, 8_000, 1}
      ] do
    @pipeline pipeline
    @track %{track_id: "prepared-track", codec: codec, sample_rate: rate, channels: channels}

    test "prepares and collects the actual #{transport} decoder through the common ingress" do
      connection_id = unique_id("prepared-ingress")
      start_supervised!({ConnectionPeerSupervisor, connection_id: connection_id})

      assert {:ok, ingress} =
               ConnectionPeerSupervisor.start_room_audio_ingress(
                 connection_id,
                 attachment(self(), snapshot(0)),
                 [
                   tenant_id: "tenant-demo",
                   room_id: "room-demo",
                   incarnation_id: "rinc-demo",
                   participant_id: "part-human"
                 ],
                 engine: Vxpipe.Gateway.TestRoomAudioEngine,
                 pipeline: @pipeline,
                 pipeline_options: [track_id: @track.track_id],
                 jitter_latency_ms: 0
               )

      assert :ok = RoomAudioIngress.await_ready(ingress)
      assert :ok = RoomAudioIngress.prepare_track(ingress, @track)
      assert {:ok, [resource, input] = resources} = RoomAudioIngress.readiness_resources(ingress)
      assert input.kind == :audio_input
      assert input.binding == connection_id
      assert input.adapter == @pipeline

      collector =
        start_supervised!(
          {Vxpipe.CallEngine.Readiness.Collector,
           owner: self(),
           incarnation_id: "rinc-demo",
           attempt_id: connection_id,
           resources: resources,
           deadline_ms: System.monotonic_time(:millisecond) + 5_000}
        )

      assert_receive {:vxpipe_readiness_changed, ^collector, %{status: :ready}}, 2_000
      assert {:ok, ^resource, :ready} = RoomAudioIngress.readiness(ingress)
      assert :ok = RoomAudioIngress.prepare_track(ingress, @track)
      unrelated = put_in(snapshot(1).effective.transcript_routes, %{})
      assert :ok = Vxpipe.CallEngine.MediaPolicy.Enforcer.apply(ingress, unrelated, 1_000)
      assert {:ok, ^resources} = RoomAudioIngress.readiness_resources(ingress)
      refute_receive {:test_room_audio, %NormalizedFrame{}}
    end
  end

  test "Telnyx ingress delivers PCM at the attached room's rate" do
    connection_id = unique_id("telnyx-room-format")
    start_supervised!({ConnectionPeerSupervisor, connection_id: connection_id})
    attachment = attachment(self(), snapshot(0))
    configuration = %{attachment.configuration | sample_rate: 16_000, frame_samples: 320}

    assert {:ok, ingress} =
             ConnectionPeerSupervisor.start_room_audio_ingress(
               connection_id,
               %{attachment | configuration: configuration},
               [
                 tenant_id: "tenant-demo",
                 room_id: "room-demo",
                 incarnation_id: "rinc-demo",
                 participant_id: "part-human"
               ],
               engine: Vxpipe.Gateway.TestRoomAudioEngine,
               pipeline: Vxpipe.Providers.Telnyx.AudioIngressPipeline,
               pipeline_options: [track_id: "track-a"]
             )

    assert :ok = RoomAudioIngress.await_ready(ingress)
    encoder = Membrane.Opus.Encoder.Native.create(16_000, 1, 2048, -1000, 3001)

    assert {:ok, packet} =
             Membrane.Opus.Encoder.Native.encode_packet(
               encoder,
               :binary.copy(<<1000::little-16>>, 320),
               320
             )

    input = %{
      audio_frame(1, 1000)
      | connection_id: connection_id,
        sample_rate: 16_000,
        channels: 1,
        timestamp: 320,
        payload: packet
    }

    assert :ok = RoomAudioIngress.push(ingress, input)
    assert_receive {:test_room_audio, %NormalizedFrame{} = frame}, 2000
    assert {frame.sample_rate, byte_size(frame.payload)} == {16_000, 640}
  end

  test "fails readiness for an initialized pipeline without a readiness adapter" do
    ingress = start_ingress(attachment(self(), snapshot(0)), pipeline: String)
    assert_receive {:test_room_audio_pipeline_started, pipeline_id, _pipeline}
    send(ingress, {:vxpipe_audio_pipeline_ready, pipeline_id})
    assert {:ok, _resource, :failed} = RoomAudioIngress.readiness(ingress)
    assert {:error, :unsupported_pipeline} = RoomAudioIngress.prepare_track(ingress, %{})
  end

  test "starts and registers the per-connection ingress through its owning supervisor" do
    connection_id = unique_id("conn-supervised")
    start_supervised!({ConnectionPeerSupervisor, connection_id: connection_id})
    attachment = attachment(self(), snapshot(7))

    assert {:ok, ingress} =
             ConnectionPeerSupervisor.start_room_audio_ingress(
               connection_id,
               attachment,
               [
                 tenant_id: "tenant-demo",
                 room_id: "room-demo",
                 incarnation_id: "rinc-demo",
                 participant_id: "part-human"
               ],
               engine: Vxpipe.Gateway.TestRoomAudioEngine,
               pipeline: Vxpipe.Gateway.TestRoomAudioPipeline,
               pipeline_supervisor: Vxpipe.Gateway.TestRoomAudioPipelineSupervisor,
               pipeline_options: [test_observer: self()],
               jitter_latency_ms: 0
             )

    assert_receive {:test_room_audio_pipeline_started, pipeline_id, _pipeline}
    assert :ok = RoomAudioIngress.push(ingress, audio_frame(1, 1_000))
    assert_receive {:test_room_audio_pipeline_push, _pipeline, %AudioFrame{sequence_number: 1}}

    send(ingress, {:vxpipe_audio_pipeline, pipeline_id, pcm_frame(0, <<1::16, 2::16>>)})

    assert_receive {:test_room_audio,
                    %NormalizedFrame{
                      connection_id: "conn-demo",
                      track_id: "track-a",
                      policy_revision: 7
                    }}
  end

  test "keeps its normalizer across membership and transcript-only revisions" do
    ingress = start_ingress(attachment(self(), snapshot(4)))
    assert_receive {:test_room_audio_pipeline_started, pipeline_id, _pipeline}
    joined = %{snapshot(5) | present_participant_ids: MapSet.new(["part-human", "support"])}
    assert :ok = Vxpipe.CallEngine.MediaPolicy.Enforcer.apply(ingress, joined, 500)
    changed = %{snapshot(6) | effective: %{snapshot(6).effective | transcript_routes: %{}}}
    assert :ok = Vxpipe.CallEngine.MediaPolicy.Enforcer.apply(ingress, changed, 500)
    refute_receive {:test_room_audio_pipeline_started, _, _}

    send(ingress, {:vxpipe_audio_pipeline, pipeline_id, pcm_frame(960, <<5::16, 6::16>>)})
    assert_receive {:test_room_audio, %NormalizedFrame{policy_revision: 4}}
  end

  test "tags normalized PCM with the committed policy and preserves sequence across a purge" do
    attachment = attachment(self(), snapshot(4))
    ingress = start_ingress(attachment)

    assert_receive {:test_room_audio_pipeline_started, first_pipeline_id, first_pipeline}
    assert :ok = RoomAudioIngress.push(ingress, audio_frame(1, 1_000))

    assert_receive {:test_room_audio_pipeline_push, ^first_pipeline,
                    %AudioFrame{sequence_number: 1}}

    send(ingress, {:vxpipe_audio_pipeline, first_pipeline_id, pcm_frame(0, <<1::16, 2::16>>)})

    assert_receive {:test_room_audio,
                    %NormalizedFrame{
                      sequence_number: 1,
                      timestamp: 0,
                      policy_revision: 4,
                      payload: <<1::16, 2::16>>
                    }}

    policy_update =
      Task.async(fn ->
        GenServer.call(
          ingress,
          {:vxpipe_apply_media_policy, put_in(snapshot(5).effective.audio_routes, %{})}
        )
      end)

    assert_receive {:test_room_audio_pipeline_started, second_pipeline_id, second_pipeline}
    refute second_pipeline_id == first_pipeline_id
    assert Task.yield(policy_update, 0) == nil

    send(ingress, {:vxpipe_audio_pipeline_ready, second_pipeline_id})
    assert Task.await(policy_update) == :ok

    assert {:error, :stale_policy_interval} =
             RoomAudioIngress.push(ingress, audio_frame(2, 1_010))

    send(ingress, {:vxpipe_audio_pipeline, first_pipeline_id, pcm_frame(960, <<3::16, 4::16>>)})
    refute_receive {:test_room_audio, %NormalizedFrame{payload: <<3::16, 4::16>>}}

    send(ingress, {:vxpipe_audio_pipeline, second_pipeline_id, pcm_frame(960, <<5::16, 6::16>>)})

    assert_receive {:test_room_audio,
                    %NormalizedFrame{
                      sequence_number: 2,
                      timestamp: 960,
                      policy_revision: 5,
                      payload: <<5::16, 6::16>>
                    }}

    assert :ok = RoomAudioIngress.push(ingress, audio_frame(2, 1_020))

    assert_receive {:test_room_audio_pipeline_push, ^second_pipeline,
                    %AudioFrame{sequence_number: 2}}
  end

  test "does not admit packets until the policy authority installs a snapshot" do
    ingress = start_ingress(attachment(self(), nil), register?: false)

    assert_receive {:test_room_audio_pipeline_started, _pipeline_id, _pipeline}
    assert {:error, :policy_unavailable} = RoomAudioIngress.push(ingress, audio_frame(1, 1_000))
  end

  test "rejects a policy revision when its clean normalizer replacement cannot start" do
    attachment = attachment(self(), snapshot(4))
    ingress = start_ingress(attachment, pipeline_options: [test_fail_generation: 2])

    assert_receive {:test_room_audio_pipeline_started, _pipeline_id, _pipeline}

    assert {:error, :test_pipeline_unavailable} =
             GenServer.call(
               ingress,
               {:vxpipe_apply_media_policy, put_in(snapshot(5).effective.audio_routes, %{})}
             )

    assert {:error, :pipeline_unavailable} =
             RoomAudioIngress.push(ingress, audio_frame(1, 1_020))
  end

  defp start_ingress(attachment, options \\ []) do
    connection_id = unique_id("conn")

    start_supervised!(
      {RoomAudioIngress,
       connection_id: connection_id,
       attachment: attachment,
       configuration: attachment.configuration,
       tenant_id: "tenant-demo",
       room_id: "room-demo",
       incarnation_id: "rinc-demo",
       participant_id: "part-human",
       owner: self(),
       clock: fn -> 1_010 end,
       engine: Vxpipe.Gateway.TestRoomAudioEngine,
       pipeline: Keyword.get(options, :pipeline, Vxpipe.Gateway.TestRoomAudioPipeline),
       pipeline_supervisor: Vxpipe.Gateway.TestRoomAudioPipelineSupervisor,
       pipeline_options:
         Keyword.merge(
           [test_observer: self(), jitter_latency: 0],
           Keyword.get(options, :pipeline_options, [])
         )}
    )
    |> tap(fn ingress ->
      assert :ok = RoomAudioIngress.start_pipeline(ingress)

      if Keyword.get(options, :register?, true) do
        assert {:ok, %Snapshot{}} =
                 Vxpipe.Gateway.TestRoomAudioEngine.register_room_audio_enforcer(
                   attachment,
                   ingress
                 )
      end
    end)
  end

  defp attachment(observer, snapshot) do
    %{
      observer: observer,
      snapshot: snapshot,
      configuration: %{
        clock_origin_ms: 900,
        sample_rate: 48_000,
        channels: 1,
        frame_samples: 960
      }
    }
  end

  defp snapshot(revision) do
    %Snapshot{
      revision: revision,
      present_participant_ids: MapSet.new(["part-human"]),
      effective: %Effective{
        audio_routes: :unrestricted,
        transcript_routes: :unrestricted,
        record_audio: true,
        save_transcripts: true
      }
    }
  end

  defp audio_frame(sequence_number, received_at) do
    %AudioFrame{
      tenant_id: "tenant-demo",
      room_id: "room-demo",
      incarnation_id: "rinc-demo",
      participant_id: "part-human",
      connection_id: "conn-demo",
      track_id: "track-a",
      codec: :opus,
      sample_rate: 48_000,
      channels: 2,
      sequence_number: sequence_number,
      timestamp: sequence_number * 960,
      payload: <<1, 2, 3>>,
      received_at: received_at
    }
  end

  defp pcm_frame(timestamp, payload) do
    %PCMFrame{
      tenant_id: "tenant-demo",
      room_id: "room-demo",
      incarnation_id: "rinc-demo",
      participant_id: "part-human",
      connection_id: "conn-demo",
      track_id: "track-a",
      timestamp: timestamp,
      sample_rate: 48_000,
      channels: 1,
      payload: payload
    }
  end

  defp unique_id(prefix), do: "#{prefix}-#{System.unique_integer([:positive, :monotonic])}"
end
