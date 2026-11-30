defmodule Vxpipe.CallEngine.Integration.MiniMaxTextToSpeechTest do
  use ExUnit.Case, async: false

  alias Vxpipe.CallEngine.Speech.{Audio, CapabilityTree, Event, Session}
  alias Vxpipe.Providers.MiniMax.{TTS, TTSSession}
  alias Vxpipe.Providers.LiveModels

  @behaviour Vxpipe.CallEngine.Speech.Socket
  alias Vxpipe.CallEngine.Speech.Socket

  @moduletag :integration
  @moduletag :live_minimax
  @moduletag :capture_log
  @moduletag timeout: 60_000

  test "an interrupted international synthesis is followed by credited mono PCM" do
    {:ok, config} =
      TTS.new(
        api_key: System.fetch_env!("MINIMAX_API_KEY"),
        model: LiveModels.speech("minimax", :tts),
        voice: LiveModels.speech("minimax", :tts_voice),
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
                    %Event{session: ^session, kind: :ready, readiness: :initialized} = ready},
                   5_000

    assert :ok = Session.ack(session, ready)
    assert {:ok, descriptor} = TTSSession.configure(model: config.model, voice: config.voice)

    assert %{channels: 1, sample_rate: 24_000, encoding: :linear16} = descriptor.format

    assert descriptor.usage_identity == %{
             provider: :minimax,
             model: config.model,
             provenance: :locally_measured
           }

    Vxpipe.CallEngine.LiveTTSCancellation.check(session)

    for phrase <- ["Hello from Vxpipe.", "One more phrase."] do
      assert {:ok, %{ref: request} = playback} = Session.speak(session, phrase)
      deadline = System.monotonic_time(:millisecond) + 30_000
      bytes = await_completion(session, request, deadline, 0)
      assert bytes > 0
      assert :ok = Session.settle_output(session, playback, div(bytes, 48))
    end

    assert :ok = Session.close(session)
  end

  test "international endpoint reports the negotiated PCM format and supplies audio before finish" do
    {:ok, config} = TTS.new(api_key: System.fetch_env!("MINIMAX_API_KEY"))

    options = [
      connect_mode: :deferred,
      connection: %{
        url: config.endpoint,
        headers: [{"authorization", "Bearer " <> config.api_key}]
      },
      transport_options: []
    ]

    socket =
      start_supervised!(%{
        id: :probe,
        start: {Socket, :start_link, [options, __MODULE__, %{owner: self()}]},
        restart: :temporary
      })

    assert_receive {:probe_event, "connected_success"}, 10_000
    :ok = Socket.send_frame(socket, {:text, JSON.encode!(TTS.start_message(config))})
    assert_receive {:probe_event, "task_started"}, 10_000
    started = System.monotonic_time(:millisecond)

    :ok =
      Socket.send_frame(
        socket,
        {:text, JSON.encode!(%{event: "task_continue", text: "Hello from Vxpipe."})}
      )

    bytes =
      receive do
        {:probe_pcm, bytes} ->
          bytes

        {:probe_failed, status} ->
          flunk("MiniMax rejected synthesis before audio (status: #{status})")
      after
        20_000 -> flunk("MiniMax returned no PCM before the deadline")
      end

    assert bytes > 0 and rem(bytes, 2) == 0
    elapsed = System.monotonic_time(:millisecond) - started

    assert_receive {:probe_format,
                    %{
                      "audio_format" => "pcm",
                      "audio_channel" => 1,
                      "audio_sample_rate" => 24_000
                    }},
                   20_000

    :ok = Socket.send_frame(socket, {:text, ~s({"event":"task_finish"})})
    assert_receive {:probe_event, "task_finished"}, 10_000

    IO.puts(
      "MiniMax international speech-2.8-turbo: first PCM in #{elapsed} ms, #{bytes} bytes, mono PCM 24000 Hz"
    )
  end

  @impl true
  def handle_frame({:text, body}, state) do
    message = JSON.decode!(body)

    case Vxpipe.Providers.MiniMax.TTSRequest.decode(body) do
      {:ok, {:chunk, pcm, _}} ->
        if byte_size(pcm) > 0, do: send(state.owner, {:probe_pcm, byte_size(pcm)})

        if info = message["extra_info"],
          do:
            send(
              state.owner,
              {:probe_format, Map.take(info, ~w(audio_format audio_channel audio_sample_rate))}
            )

      {:ok, event} ->
        send(state.owner, {:probe_event, event})

      _ ->
        status =
          case message do
            %{"base_resp" => %{"status_code" => code}} when is_integer(code) -> code
            _ -> :unknown
          end

        send(state.owner, {:probe_failed, status})
    end

    {:ok, state}
  end

  @impl true
  def handle_disconnect(_, state), do: {:ok, state}

  defp await_completion(session, request, deadline, bytes) do
    remaining = deadline - System.monotonic_time(:millisecond)
    assert remaining > 0, "MiniMax synthesis exceeded its deadline"

    receive do
      {:vxpipe_speech_audio,
       %Audio{session: ^session, request_ref: ^request, payload: pcm} = audio} ->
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
        flunk("MiniMax session closed before synthesis completion")
    after
      remaining -> flunk("MiniMax synthesis did not complete")
    end
  end
end
