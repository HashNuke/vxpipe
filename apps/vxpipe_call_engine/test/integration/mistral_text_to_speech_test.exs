defmodule Vxpipe.CallEngine.Integration.MistralTextToSpeechTest do
  use ExUnit.Case, async: false

  alias Vxpipe.CallEngine.Speech.{Audio, CapabilityTree, Event, Session}
  alias Vxpipe.Providers.Mistral.{TTS, TTSSession}

  @moduletag :live_providers
  @moduletag :live_mistral
  @moduletag :capture_log
  @moduletag timeout: 60_000

  test "successive phrases reuse one live socket with credited PCM" do
    {:ok, config} =
      TTS.new(
        api_key: System.fetch_env!("MISTRAL_API_KEY"),
        model: "voxtral-mini-tts-3-0",
        voice: "voice_447",
        sample_rate: 24_000
      )

    tree = start_supervised!({CapabilityTree, owner: self()})

    assert {:ok, session, :starting} =
             Session.start(CapabilityTree.scope(tree),
               provider: TTSSession,
               options: [
                 model: config.model,
                 voice: config.voice,
                 sample_rate: config.sample_rate
               ],
               private: [config: config]
             )

    assert_receive {:vxpipe_speech,
                    %Event{session: ^session, kind: :ready, readiness: :provider_acknowledged} =
                      ready},
                   15_000

    assert :ok = Session.ack(session, ready)

    assert {:ok, descriptor} = TTSSession.configure(model: config.model, voice: config.voice)

    assert descriptor.usage_identity == %{
             provider: :mistral,
             model: config.model,
             provenance: :locally_measured
           }

    Vxpipe.CallEngine.LiveTTSCancellation.check(session)

    for phrase <- ["Hello from Vxpipe.", "One more phrase."] do
      started_at = System.monotonic_time(:millisecond)
      assert {:ok, %{ref: request} = playback} = Session.speak(session, phrase)
      deadline = started_at + 30_000
      bytes = await_completion(session, request, deadline, 0)
      assert bytes > 0
      assert :ok = Session.settle_output(session, playback, div(bytes, 48))
    end

    assert :ok = Session.close(session)
  end

  defp await_completion(session, request, deadline, bytes) do
    remaining = deadline - System.monotonic_time(:millisecond)
    assert remaining > 0, "Mistral synthesis exceeded its deadline"

    receive do
      {:vxpipe_speech_audio,
       %Audio{session: ^session, request_ref: ^request, payload: pcm} = audio} ->
        if bytes == 0 do
          IO.puts(
            "Mistral TTS voxtral-mini-tts-3-0 first PCM at #{System.monotonic_time(:millisecond) - (deadline - 30_000)} ms, 24 kHz mono s16le"
          )
        end

        assert byte_size(pcm) > 0 and rem(byte_size(pcm), 2) == 0

        assert bytes + byte_size(pcm) <= 24_000 * 2 * 10,
               "short phrase exceeded ten seconds of PCM"

        assert :ok = Session.validate_audio(session, audio)
        assert :ok = Session.ack_audio(session, audio)
        await_completion(session, request, deadline, bytes + byte_size(pcm))

      {:vxpipe_speech,
       %Event{session: ^session, request_ref: ^request, kind: :input_submitted} = event} ->
        assert :ok = Session.ack(session, event)
        await_completion(session, request, deadline, bytes)

      {:vxpipe_speech, %Event{session: ^session, request_ref: ^request, kind: :completed} = event} ->
        assert :ok = Session.ack(session, event)
        bytes

      {:vxpipe_speech_closed, ^session, _reason} ->
        flunk("Mistral session closed before synthesis completion")
    after
      remaining -> flunk("Mistral synthesis did not complete")
    end
  end
end
