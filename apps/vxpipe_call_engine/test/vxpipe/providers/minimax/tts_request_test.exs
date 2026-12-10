defmodule Vxpipe.Providers.MiniMax.TTSRequestTest do
  use ExUnit.Case, async: true
  alias Vxpipe.CallEngine.TestSpeechWireServer
  alias Vxpipe.CallEngine.Speech.ConversationLanguages
  alias Vxpipe.Providers.MiniMax.{TTS, TTSRequest}

  test "one supported preference controls boost independently of the saved voice" do
    for {tags, boost} <- [
          {[], "auto"},
          {["am"], "auto"},
          {["am", "fr-CA", "en"], "French"},
          {["cmn-Hans-CN"], "Chinese"},
          {["yue"], "Chinese,Yue"}
        ] do
      hints = ConversationLanguages.resolve(tags, :tts, "minimax", "speech-2.8-turbo")
      {:ok, config} = TTS.new(api_key: "synthetic", language: List.first(hints))
      assert TTS.start_message(config).language_boost == boost
      assert TTS.start_message(config).voice_setting.voice_id == "English_expressive_narrator"
    end
  end

  @tag :integration
  test "streams credited PCM between continuations and waits for task_finished" do
    server = start_supervised!({TestSpeechWireServer, owner: self()})
    {:ok, config} = TTS.new(api_key: "synthetic")
    owner = self()

    task =
      Task.async(fn ->
        TTSRequest.run(
          %{config | endpoint: TestSpeechWireServer.endpoint(server)},
          String.duplicate("A", 300),
          fn pcm ->
            send(owner, {:pcm, pcm})
            :ok
          end
        )
      end)

    assert_receive {:speech_wire_connected, wire}, 2000
    push(wire, %{event: "connected_success"})

    assert %{
             "event" => "task_start",
             "audio_setting" => %{"channel" => 1, "format" => "pcm", "sample_rate" => 16000}
           } = frame(wire)

    push(wire, %{event: "task_started"})
    assert %{"event" => "task_continue", "text" => first} = frame(wire)
    pcm = :binary.copy(<<250, 0>>, 80_000)

    push(wire, %{
      event: "task_continued",
      data: %{audio: Base.encode16(pcm)},
      extra_info: %{audio_sample_rate: 16000},
      is_final: false
    })

    assert collect_pcm(byte_size(pcm), []) == pcm
    push(wire, %{event: "task_continued", is_final: true})
    assert %{"event" => "task_continue", "text" => second} = frame(wire)
    assert first <> second == String.duplicate("A", 300)
    push(wire, %{event: "task_continued", is_final: true})
    assert %{"event" => "task_finish"} = frame(wire)
    assert Task.yield(task, 0) == nil
    push(wire, %{event: "task_finished"})
    assert Task.await(task) == :ok
  end

  test "malformed hex, unaligned PCM and application failures stay value-free" do
    for message <- [
          %{event: "task_continued", data: %{audio: "00xz"}},
          %{event: "task_continued", data: %{audio: "00"}},
          %{event: "task_finished", base_resp: %{status_code: 1008, status_msg: "private"}}
        ] do
      assert {:error, :provider_failure} = TTSRequest.decode(JSON.encode!(message))
    end
  end

  test "accepts the documented continuation example without event and verifies reported PCM metadata" do
    body = %{
      data: %{audio: "0200"},
      is_final: true,
      extra_info: %{audio_format: "pcm", audio_sample_rate: 24000, audio_channel: 1}
    }

    for {options, rate} <- [{[], 16_000}, {[sample_rate: 24_000], 24_000}] do
      assert {:ok, config} = TTS.new([api_key: "fixture"] ++ options)
      assert TTS.start_message(config).audio_setting.sample_rate == rate
      assert {:ok, descriptor} = Vxpipe.Providers.MiniMax.TTSSession.configure(options)
      assert descriptor.format.sample_rate == rate
    end

    assert {:ok, {:chunk, <<2, 0>>, true}} = TTSRequest.decode(JSON.encode!(body))

    assert {:error, :provider_failure} = TTSRequest.decode(JSON.encode!(body), 16_000)

    for info <- [%{audio_format: "mp3"}, %{audio_sample_rate: 32000}, %{audio_channel: 2}] do
      assert {:error, :provider_failure} =
               TTSRequest.decode(
                 JSON.encode!(Map.merge(body, %{event: "task_continued", extra_info: info}))
               )
    end
  end

  @tag :integration
  test "an unacknowledged connection times out and closes the socket without submitting text" do
    server = start_supervised!({TestSpeechWireServer, owner: self()})
    {:ok, config} = TTS.new(api_key: "synthetic")

    task =
      Task.async(fn ->
        TTSRequest.run(
          %{config | endpoint: TestSpeechWireServer.endpoint(server)},
          "Test",
          fn _ -> :ok end
        )
      end)

    assert_receive {:speech_wire_connected, wire}, 2000
    assert Task.await(task, 12_000) == {:error, :provider_timeout}
    assert_receive {:speech_wire_closed, ^wire}
    refute_received {:speech_wire_frame, ^wire, :text, _}
  end

  defp collect_pcm(0, acc), do: acc |> Enum.reverse() |> IO.iodata_to_binary()

  defp collect_pcm(remaining, acc) do
    assert_receive {:pcm, chunk}, 1000
    assert byte_size(chunk) in 2..3200
    collect_pcm(remaining - byte_size(chunk), [chunk | acc])
  end

  defp push(wire, message), do: send(wire, {:send, [text: JSON.encode!(message)]})

  defp frame(wire) do
    assert_receive {:speech_wire_frame, ^wire, :text, body}, 1000
    JSON.decode!(body)
  end
end
