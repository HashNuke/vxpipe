defmodule Vxpipe.Providers.Twilio.AudioIngressPipelineTest do
  use ExUnit.Case, async: false

  alias Vxpipe.CallEngine.Media.AudioFrame
  alias Vxpipe.Gateway.Media.PCMFrame
  alias Vxpipe.Providers.Twilio.AudioIngressPipeline

  @pipeline_timeout 2_000

  test "decodes Twilio PCMU into room-aligned 48 kHz mono PCM without FFmpeg" do
    pipeline_id = start_pipeline()

    assert :ok =
             AudioIngressPipeline.push(
               pipeline_id,
               frame(4, 60, 1_043, :binary.copy(<<0xFF>>, 160))
             )

    assert_receive {:vxpipe_audio_pipeline, ^pipeline_id,
                    %PCMFrame{
                      track_id: "stream-1",
                      timestamp: 1_920,
                      sample_rate: 48_000,
                      channels: 1,
                      payload: pcm
                    }},
                   @pipeline_timeout

    assert pcm == :binary.copy(<<0::little-signed-16>>, 960)
  end

  test "collects the initialized phone input before any media without changing its pinned format" do
    pipeline_id = start_pipeline()
    track = %{track_id: "stream-1", codec: :pcmu, sample_rate: 8000, channels: 1}
    assert :ok = AudioIngressPipeline.prepare_track(pipeline_id, track)
    assert {:ok, resource, _status} = AudioIngressPipeline.readiness(pipeline_id)
    assert resource.kind == :audio_input
    assert resource.scope == {:participant, "part-human"}
    assert resource.binding == "conn-demo"

    collector =
      start_supervised!(
        {Vxpipe.CallEngine.Readiness.Collector,
         owner: self(),
         incarnation_id: "rinc-demo",
         attempt_id: "phone-input",
         resources: [resource],
         deadline_ms: System.monotonic_time(:millisecond) + 5_000}
      )

    assert_receive {:vxpipe_readiness_changed, ^collector, %{status: :ready}}, @pipeline_timeout
    assert {:ok, ^resource, :ready} = AudioIngressPipeline.readiness(pipeline_id)
    assert :ok = AudioIngressPipeline.prepare_track(pipeline_id, track)

    assert {:error, :wrong_track} =
             AudioIngressPipeline.prepare_track(pipeline_id, %{track | track_id: "other"})

    assert {:error, :unsupported_audio} =
             AudioIngressPipeline.prepare_track(pipeline_id, %{track | sample_rate: 48_000})

    assert {:ok, ^resource, :ready} = AudioIngressPipeline.readiness(pipeline_id)
    refute_receive {:vxpipe_audio_pipeline, ^pipeline_id, %PCMFrame{}}
  end

  test "rejects another identity, format, track, or stale provider chunk" do
    pipeline_id = start_pipeline()
    input = frame(4, 60, 1_043, :binary.copy(<<0xFF>>, 160))

    for {field, value, reason} <- [
          {:connection_id, "conn-other", :wrong_connection},
          {:tenant_id, "tenant-other", :wrong_tenant},
          {:room_id, "room-other", :wrong_room},
          {:incarnation_id, "rinc-other", :wrong_incarnation},
          {:participant_id, "part-other", :wrong_participant},
          {:track_id, "stream-other", :wrong_track},
          {:codec, :opus, :unsupported_audio},
          {:sample_rate, 48_000, :unsupported_audio},
          {:channels, 2, :unsupported_audio}
        ] do
      assert {:error, ^reason} =
               AudioIngressPipeline.push(pipeline_id, Map.put(input, field, value))
    end

    assert :ok = AudioIngressPipeline.push(pipeline_id, input)

    assert {:error, :stale_sequence} =
             AudioIngressPipeline.push(pipeline_id, %{input | timestamp: 80})

    assert {:error, :stale_timestamp} =
             AudioIngressPipeline.push(pipeline_id, %{
               input
               | sequence_number: 5,
                 timestamp: 40
             })
  end

  test "converts consecutive PCMU packets to 16 kHz with interpolation across the boundary" do
    id = start_pipeline(%{sample_rate: 16_000, frame_samples: 320, channels: 1})
    assert :ok = AudioIngressPipeline.push(id, frame(1, 0, 1000, :binary.copy(<<0xFF>>, 160)))
    assert :ok = AudioIngressPipeline.push(id, frame(2, 20, 1020, :binary.copy(<<0x80>>, 160)))
    assert_receive {:vxpipe_audio_pipeline, ^id, %PCMFrame{} = first}, @pipeline_timeout
    assert {first.sample_rate, first.timestamp, byte_size(first.payload)} == {16_000, 0, 640}
    assert_receive {:vxpipe_audio_pipeline, ^id, %PCMFrame{} = second}, @pipeline_timeout
    assert {second.timestamp, byte_size(second.payload)} == {320, 640}
    assert <<16_062::little-signed-16, 32_124::little-signed-16, _::binary>> = second.payload
  end

  test "decoded SIP PCM bypasses the PCMU decoder for room and private ingress" do
    id = start_pipeline(%{sample_rate: 16000, frame_samples: 320, channels: 1}, true)
    pcm = :binary.copy(<<0, 1, 2, 3>>, 160)
    frame = %{frame(1, 0, 1000, pcm) | codec: :linear16, sample_rate: 16000}

    assert :ok =
             AudioIngressPipeline.prepare_track(
               id,
               Map.take(frame, [:codec, :sample_rate, :channels, :track_id])
             )

    assert :ok = AudioIngressPipeline.push(id, frame)

    assert_receive {:vxpipe_audio_pipeline, ^id, %PCMFrame{payload: ^pcm, timestamp: 0}},
                   @pipeline_timeout
  end

  test "a newly admitted input cannot be aligned to a frame before its opening" do
    id = start_pipeline(%{sample_rate: 16_000, frame_samples: 320, channels: 1}, false, true)
    assert :ok = AudioIngressPipeline.push(id, frame(1, 0, 1043, :binary.copy(<<0xFF>>, 160)))
    assert_receive {:vxpipe_audio_pipeline, ^id, %PCMFrame{timestamp: 960}}, @pipeline_timeout
  end

  defp start_pipeline(
         format \\ %{sample_rate: 48_000, channels: 1, frame_samples: 960},
         wideband \\ false,
         align_forward \\ false
       ) do
    pipeline_id = unique_id("twilio-audio-ingress")

    _supervisor =
      start_supervised!(
        {AudioIngressPipeline,
         wideband: wideband,
         automatic_pickup: align_forward,
         room_format: format,
         pipeline_id: pipeline_id,
         owner: self(),
         tenant_id: "tenant-demo",
         room_id: "room-demo",
         incarnation_id: "rinc-demo",
         participant_id: "part-human",
         connection_id: "conn-demo",
         track_id: "stream-1",
         clock_origin_ms: 1_000}
      )

    assert_receive {:vxpipe_audio_pipeline_ready, ^pipeline_id}, @pipeline_timeout
    pipeline_id
  end

  defp frame(sequence_number, timestamp, received_at, payload) do
    %AudioFrame{
      tenant_id: "tenant-demo",
      room_id: "room-demo",
      incarnation_id: "rinc-demo",
      participant_id: "part-human",
      connection_id: "conn-demo",
      track_id: "stream-1",
      codec: :pcmu,
      sample_rate: 8_000,
      channels: 1,
      sequence_number: sequence_number,
      timestamp: timestamp,
      payload: payload,
      received_at: received_at
    }
  end

  defp unique_id(prefix), do: "#{prefix}-#{System.unique_integer([:positive, :monotonic])}"
end
