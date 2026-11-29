defmodule Vxpipe.CallEngine.Integration.MistralSpeechToTextTest do
  use ExUnit.Case, async: false
  @moduletag :live_providers
  @moduletag :live_mistral
  @moduletag :capture_log
  @moduletag timeout: 60_000
  alias Vxpipe.CallEngine.Speech.{CapabilityTree, Event, Session}
  alias Vxpipe.Providers.Mistral.{STT, STTSession}
  alias Vxpipe.Providers.Deepgram.LiveFixture

  test "two paced public phrases ends semantically and drains finite input" do
    # Reuse committed public PCM; this test never generates another provider's sample.
    pcm = File.read!(LiveFixture.pcm_path()) <> :binary.copy(<<0, 0>>, 16_000 * 4)
    assert byte_size(pcm) <= 16_000 * 2 * 10
    assert rem(byte_size(pcm), 640) == 0

    {:ok, config} =
      STT.new(
        api_key: System.fetch_env!("MISTRAL_API_KEY"),
        model: "voxtral-mini-transcribe-realtime-3-0"
      )

    tree = start_supervised!({CapabilityTree, owner: self()})

    assert {:ok, session, :starting} =
             Session.start(CapabilityTree.scope(tree),
               provider: STTSession,
               options: [model: config.model],
               private: [config: config],
               start_timeout: 15_000
             )

    assert_receive {:vxpipe_speech, %Event{session: ^session, kind: :ready} = ready}, 15_000
    assert :ok = Session.ack(session, ready)

    started_at = System.monotonic_time(:millisecond)
    send(self(), {:pace, pcm <> pcm})
    turns = collect(session, started_at + 45_000, [], [], started_at)

    assert length(turns) == 2

    assert Enum.all?(turns, &(String.downcase(&1) =~ "telescope")),
           "recognition did not preserve the known public phrase's final word"

    assert :ok = Session.close(session)
  end

  defp collect(session, deadline, started, ended, first_transcript_clock) do
    remaining = max(deadline - System.monotonic_time(:millisecond), 0)

    receive do
      {:pace, <<frame::binary-size(640), rest::binary>>} ->
        assert :ok = Session.push_audio(session, frame)
        Process.send_after(self(), {:pace, rest}, 20)
        collect(session, deadline, started, ended, first_transcript_clock)

      {:pace, <<>>} ->
        assert :ok = STTSession.finish_input(Session.provider(session))
        collect(session, deadline, started, ended, first_transcript_clock)

      {:vxpipe_speech, %Event{session: ^session} = event} ->
        assert :ok = Session.ack(session, event)

        case event.kind do
          :speech_started ->
            collect(session, deadline, [event.turn_ref | started], ended, first_transcript_clock)

          :turn_ended ->
            assert event.turn_ref in started and event.endpointing == :provider_semantic
            collect(session, deadline, started, [event.text | ended], first_transcript_clock)

          :input_finished ->
            Enum.reverse(ended)

          :transcript when is_integer(first_transcript_clock) ->
            assert event.turn_ref in started

            IO.puts(
              "Mistral STT voxtral-mini-transcribe-realtime-3-0 first transcript #{System.monotonic_time(:millisecond) - first_transcript_clock} ms"
            )

            collect(session, deadline, started, ended, nil)

          kind when kind in [:transcript, :eager_turn_ended, :turn_resumed] ->
            assert event.turn_ref in started
            collect(session, deadline, started, ended, first_transcript_clock)
        end

      {:vxpipe_speech_closed, ^session, _safe_reason} ->
        flunk("Mistral recognition failed before finite completion")
    after
      remaining -> flunk("Mistral recognition exceeded its bounded drain deadline")
    end
  end
end
