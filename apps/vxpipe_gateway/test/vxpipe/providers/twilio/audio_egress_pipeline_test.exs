defmodule Vxpipe.Providers.Twilio.AudioEgressPipelineTest do
  use ExUnit.Case, async: false

  alias Vxpipe.CallEngine.Media.MixedFrame
  alias Vxpipe.Providers.Twilio.AudioEgressPipeline

  @pipeline_timeout 2_000

  test "encodes authorized room PCM as paced Twilio PCMU media envelopes" do
    pipeline_id = start_pipeline()

    assert :ok = AudioEgressPipeline.push(pipeline_id, frame(0, 0))
    assert :ok = AudioEgressPipeline.push(pipeline_id, frame(960, 1_000))

    assert_receive {:vxpipe_twilio_socket_send, first_message}, @pipeline_timeout
    assert_receive {:vxpipe_twilio_socket_send, second_message}, @pipeline_timeout

    assert media_payload(first_message) == :binary.copy(<<0xFF>>, 160)
    assert byte_size(media_payload(second_message)) == 160

    assert_receive {:vxpipe_room_audio_output_sent, ^pipeline_id, 0}, @pipeline_timeout
    assert_receive {:vxpipe_room_audio_output_sent, ^pipeline_id, 960}, @pipeline_timeout
  end

  test "rejects mixer output outside the pinned subscription and room format" do
    pipeline_id = start_pipeline()
    valid = frame(0, 0)

    for {field, value, reason} <- [
          {:tenant_id, "tenant-other", :wrong_tenant},
          {:room_id, "room-other", :wrong_room},
          {:incarnation_id, "rinc-other", :wrong_incarnation},
          {:subscription_id, "subscription-other", :wrong_subscription},
          {:recipient_participant_id, "part-other", :wrong_participant},
          {:mode, :individual_track, :unsupported_mode},
          {:sample_rate, 16_000, :unsupported_audio},
          {:channels, 2, :unsupported_audio},
          {:payload, <<1, 2>>, :unsupported_audio},
          {:timestamp, 1, :unaligned_timestamp}
        ] do
      assert {:error, ^reason} =
               AudioEgressPipeline.push(pipeline_id, Map.put(valid, field, value))
    end
  end

  test "encodes 16 kHz room PCM to 160 PCMU bytes and acknowledges the room clock" do
    id = start_pipeline(%{sample_rate: 16_000, frame_samples: 320, channels: 1})
    pcm = :binary.copy(<<-1000::little-signed-16, 1000::little-signed-16>>, 160)

    assert :ok =
             AudioEgressPipeline.push(id, %{frame(320, 0) | sample_rate: 16_000, payload: pcm})

    assert_receive {:vxpipe_twilio_socket_send, message}, @pipeline_timeout
    assert media_payload(message) == :binary.copy(<<0xFF>>, 160)
    assert_receive {:vxpipe_room_audio_output_sent, ^id, 320}, @pipeline_timeout
  end

  defp start_pipeline(format \\ %{sample_rate: 48_000, frame_samples: 960, channels: 1}) do
    pipeline_id = unique_id("twilio-audio-egress")

    _supervisor =
      start_supervised!(
        {AudioEgressPipeline,
         room_format: format,
         pipeline_id: pipeline_id,
         owner: self(),
         socket_owner: self(),
         stream_id: "MZ00000000000000000000000000000000",
         subscription_id: "subscription-output",
         tenant_id: "tenant-demo",
         room_id: "room-demo",
         incarnation_id: "rinc-demo",
         participant_id: "part-human"}
      )

    assert_receive {:vxpipe_room_audio_output_ready, ^pipeline_id}, @pipeline_timeout
    pipeline_id
  end

  defp media_payload(message) do
    assert %{
             "event" => "media",
             "streamSid" => "MZ00000000000000000000000000000000",
             "media" => %{"payload" => encoded}
           } = JSON.decode!(message)

    assert {:ok, packet} = Base.decode64(encoded)
    packet
  end

  defp frame(timestamp, sample) do
    %MixedFrame{
      tenant_id: "tenant-demo",
      room_id: "room-demo",
      incarnation_id: "rinc-demo",
      subscription_id: "subscription-output",
      recipient_participant_id: "part-human",
      mode: :mix_minus,
      source_participant_ids: ["part-other"],
      timestamp: timestamp,
      policy_revision: 2,
      sample_rate: 48_000,
      channels: 1,
      payload: :binary.copy(<<sample::little-signed-16>>, 960)
    }
  end

  defp unique_id(prefix), do: "#{prefix}-#{System.unique_integer([:positive, :monotonic])}"
end
