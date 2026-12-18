defmodule Vxpipe.Gateway.Probe.SpeechTest do
  use ExUnit.Case, async: true

  alias Vxpipe.Gateway.Probe.Speech
  alias Vxpipe.CallEngine.Speech.CapabilityTree
  alias Vxpipe.Providers.MorseCode.{STTSession, TTSSession}

  test "independent synthesis and recognition exchange bounded mono PCM at the peer rate" do
    tts = %{provider: {TTSSession, [sample_rate: 24_000]}, provider_private: []}
    stt = %{provider: {STTSession, [sample_rate: 16_000]}, provider_private: []}
    tree = start_supervised!({CapabilityTree, owner: self()})
    scope = CapabilityTree.scope(tree)
    assert {:ok, pcm} = Speech.synthesize(scope, tts, "SOS")
    assert byte_size(pcm) in 1000..960_000
    assert {:ok, listener} = Speech.listen(scope, stt)
    input = pcm <> :binary.copy(<<0>>, 64000)

    for <<chunk::binary-size(640) <- input>> do
      assert :ok = Speech.feed(listener, chunk)
      send(self(), :drain)
      drain(listener)
    end

    assert_receive {:heard, "SOS"}, 1000
  end

  test "an absent or incompatible speech selection cannot start paid work" do
    assert {:error, :speech_unavailable} = Speech.format(nil, :stt)
    assert {:error, :speech_unavailable} = Speech.format(%{provider: {STTSession, []}}, :tts)
  end

  test "missing bindings and invalid text fail before opening speech" do
    assert {:error, :speech_unavailable} = Speech.listen(nil, nil)
    assert {:error, :speech_unavailable} = Speech.synthesize(nil, nil, "hello")
    tts = %{provider: {TTSSession, []}, provider_private: []}
    assert {:error, :invalid_text} = Speech.synthesize(nil, tts, "")
    assert {:error, :invalid_text} = Speech.synthesize(nil, tts, String.duplicate("a", 4097))
  end

  @tag timeout: 5000
  test "provider startup failure closes the allocation without waiting for readiness" do
    tree = start_supervised!({CapabilityTree, owner: self()})
    tts = %{provider: {TTSSession, []}, provider_private: [chunk_duration_ms: 0]}
    assert {:error, :speech_failed} = Speech.synthesize(CapabilityTree.scope(tree), tts, "SOS")
  end

  defp drain(listener) do
    receive do
      {:vxpipe_speech, event} ->
        case Speech.receive_event(listener, event) do
          {:heard, text} -> send(self(), {:heard, text})
          :ok -> :ok
        end

        drain(listener)

      :drain ->
        :ok
    end
  end
end
