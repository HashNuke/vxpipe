defmodule Vxpipe.CallEngine.Speech.STTSessionTest do
  use ExUnit.Case, async: true
  @moduletag :capture_log

  alias Vxpipe.CallEngine.Provider.MorseCode.Config
  alias Vxpipe.CallEngine.Provider.MorseCodeSTT.Session, as: MorseSession
  alias Vxpipe.CallEngine.Speech.{CapabilityTree, Channel, Event, Session}
  alias Vxpipe.CallEngine.{SpeechSessionOwner, SpeechSessionProbe}

  @reference_runs [
    {:tone, 1},
    {:silence, 1},
    {:tone, 1},
    {:silence, 1},
    {:tone, 1},
    {:silence, 3},
    {:tone, 3},
    {:silence, 1},
    {:tone, 3},
    {:silence, 1},
    {:tone, 3},
    {:silence, 3},
    {:tone, 1},
    {:silence, 1},
    {:tone, 1},
    {:silence, 1},
    {:tone, 1},
    {:silence, 7},
    {:tone, 1},
    {:silence, 1},
    {:tone, 1},
    {:silence, 1},
    {:tone, 3},
    {:silence, 1},
    {:tone, 3},
    {:silence, 1},
    {:tone, 3},
    {:silence, 14}
  ]

  test "independent odd-sized PCM becomes ordered typed transcript events" do
    session = start_session(provider: MorseSession, owner: self())
    assert_receive {:vxpipe_speech, %Event{session: ^session, kind: :ready} = ready}
    assert :ok = Session.ack(session, ready)
    assert {:ok, config} = Config.new()

    config
    |> then(&reference_pcm(@reference_runs, &1))
    |> split_repeatedly([1, 319, 47, 641, 2_003])
    |> Enum.each(fn chunk -> assert :ok = Session.push_audio(session, chunk) end)

    events = receive_turn(session, [])
    assert Enum.map(events, & &1.sequence) == Enum.to_list(2..(length(events) + 1))
    assert Enum.count(events, &(&1.kind == :speech_started)) == 1
    assert %Event{kind: :turn_ended, text: "SOS 2", turn_ref: turn_ref} = List.last(events)
    assert is_reference(turn_ref)
    assert Enum.all?(events, &(&1.turn_ref == turn_ref and &1.generation == ready.generation))
    assert Enum.all?(events, &is_nil(&1.provider_request_id))

    assert Enum.map(Enum.filter(events, &(&1.kind == :transcript)), & &1.text) ==
             ["S", "SO", "SOS", "SOS 2"]

    tree = Session.tree(session)
    monitor = Process.monitor(tree)
    assert :ok = Session.close(session)
    assert_receive {:DOWN, ^monitor, :process, ^tree, _reason}
  end

  test "configuration is closed, pure and truthful about local evidence" do
    for options <- [
          [auth: "private-value"],
          [endpoint: "https://invalid"],
          [:bad],
          :bad,
          [sample_rate: 44_100],
          [sample_rate: 8_000, sample_rate: 16_000]
        ] do
      assert {:error, :invalid_configuration} = MorseSession.configure(options)
    end

    for rate <- [8_000, 16_000, 24_000, 48_000] do
      assert {:ok, descriptor} = MorseSession.configure(sample_rate: rate)

      assert descriptor.format == %{
               encoding: :linear16,
               container: :raw,
               sample_rate: rate,
               channels: 1,
               byte_order: :little,
               signed?: true
             }

      assert descriptor.readiness == :initialized
      assert descriptor.endpointing == :provider_gap
      assert descriptor.usage_identity.provenance == :locally_measured
      assert descriptor.speech_start?
      refute descriptor.eager_end?
      refute descriptor.resume?
    end
  end

  test "rejects malformed, empty and oversized input without consuming audio" do
    session = start_session(provider: MorseSession)
    assert_receive {:vxpipe_speech, ready}
    assert :ok = Session.ack(session, ready)
    assert {:error, :invalid_audio} = Session.push_audio(session, :bad)
    assert {:error, :invalid_audio_size} = Session.push_audio(session, <<>>)

    assert {:error, :invalid_audio_size} =
             Session.push_audio(session, :binary.copy(<<0>>, 131_073))

    assert :ok = Session.push_audio(session, <<0>>)
    assert :ok = Session.push_audio(session, <<0>>)
  end

  test "validates exact envelopes and delivers only one event until acknowledged" do
    session = start_session(provider: MorseSession)
    assert_receive {:vxpipe_speech, ready}
    assert {:ok, config} = Config.new()
    assert :ok = Session.push_audio(session, reference_pcm([{:tone, 1}, {:silence, 14}], config))
    refute_received {:vxpipe_speech, _event}
    assert {:error, :stale_event} = Session.ack(session, %{ready | generation: make_ref()})
    assert {:error, :stale_event} = Session.ack(session, %{ready | text: "forged"})
    assert :ok = Session.ack(session, ready)
    assert_receive {:vxpipe_speech, %Event{kind: :speech_started} = started}
    assert {:error, :stale_event} = Session.ack(session, ready)
    refute_received {:vxpipe_speech, _event}
    assert :ok = Session.ack(session, started)
    assert_receive {:vxpipe_speech, %Event{kind: :transcript} = transcript}
    assert :ok = Session.ack(session, transcript)
    assert_receive {:vxpipe_speech, %Event{kind: :turn_ended} = ended}
    assert :ok = Session.ack(session, ended)
  end

  test "close discards an unfinished mark and is idempotent" do
    session = start_session(provider: MorseSession)
    assert_receive {:vxpipe_speech, ready}
    assert :ok = Session.ack(session, ready)
    assert {:ok, config} = Config.new()
    assert :ok = Session.push_audio(session, reference_pcm([{:tone, 1}], config))
    assert_receive {:vxpipe_speech, %Event{kind: :speech_started} = started}
    assert :ok = Session.ack(session, started)
    tree = Session.tree(session)
    monitor = Process.monitor(tree)
    assert :ok = Session.close(session)
    assert_receive {:DOWN, ^monitor, :process, ^tree, _reason}
    assert :ok = Session.close(session)
    assert {:error, :closed} = Session.ack(session, started)
    refute_received {:vxpipe_speech, _event}
  end

  test "overflow is bounded and fails even when event credit is withheld" do
    session = start_session(provider: MorseSession)
    assert_receive {:vxpipe_speech, _ready}
    tree = Session.tree(session)
    monitor = Process.monitor(tree)
    assert {:ok, config} = Config.new()
    audio = reference_pcm([{:tone, 1}, {:silence, 14}], config)

    for _index <- 1..11, do: Session.push_audio(session, audio)

    assert_receive {:vxpipe_speech_closed, ^session, :event_overflow}
    assert_receive {:DOWN, ^monitor, :process, ^tree, _reason}
    refute_received {:vxpipe_speech, _event}
  end

  test "owner loss tears down the session and provider" do
    owner = start_supervised!({SpeechSessionOwner, self()})
    session = start_session(provider: MorseSession, owner: owner)
    provider = Session.provider(session)
    tree = Session.tree(session)
    session_monitor = Process.monitor(tree)
    provider_monitor = Process.monitor(provider)
    assert {:error, :not_owner} = Session.push_audio(session, <<0, 0>>)
    GenServer.stop(owner)
    assert_receive {:DOWN, ^session_monitor, :process, ^tree, _reason}
    assert_receive {:DOWN, ^provider_monitor, :process, ^provider, _reason}
  end

  test "owner loss during held startup prevents early readiness and kills the provider" do
    owner = start_supervised!({SpeechSessionOwner, self()})

    {:ok, session, :starting} =
      begin_session(
        provider: SpeechSessionProbe,
        owner: owner,
        private: [observer: self(), hold_start?: true]
      )

    assert_receive {:probe_initializing, provider, _channel}
    tree = Session.tree(session)
    monitor = Process.monitor(provider)
    tree_monitor = Process.monitor(tree)
    refute_received {:speech_owner, ^owner, {:vxpipe_speech, _event}}
    GenServer.stop(owner)
    assert_receive {:DOWN, ^monitor, :process, ^provider, _reason}
    assert_receive {:DOWN, ^tree_monitor, :process, ^tree, _reason}
  end

  test "startup deadline also fences ready emitted from an unfinished init" do
    {:ok, session, :starting} =
      begin_session(
        provider: SpeechSessionProbe,
        start_timeout: 100,
        private: [observer: self(), hold_start?: true]
      )

    assert_receive {:probe_initializing, provider, _channel}
    monitor = Process.monitor(provider)
    refute_received {:vxpipe_speech, _event}
    assert_receive {:vxpipe_speech_closed, ^session, reason}, 1_000
    assert reason in [:startup_timeout, :initialization_failed]
    assert_receive {:DOWN, ^monitor, :process, ^provider, _reason}
    refute_received {:vxpipe_speech, _event}
  end

  test "input timeout retires the session before another submission can be admitted" do
    session =
      start_session(
        provider: SpeechSessionProbe,
        call_timeout: 20,
        private: [observer: self(), trap_exits?: true, hold_input?: true]
      )

    assert_receive {:probe_initializing, provider, _channel}
    on_exit(fn -> Process.exit(provider, :kill) end)
    assert_receive {:vxpipe_speech, ready}
    assert :ok = Session.ack(session, ready)
    monitor = Process.monitor(provider)
    assert {:error, :session_failed} = Session.push_audio(session, <<0, 0>>)
    assert_receive {:probe_input, ^provider}
    assert_receive {:DOWN, ^monitor, :process, ^provider, _reason}
    assert {:error, :closed} = Session.push_audio(session, <<0, 0>>)
    refute_received {:probe_input, _provider}
  end

  test "provider failure settles pending input and drains accepted final evidence" do
    session =
      start_session(
        provider: SpeechSessionProbe,
        call_timeout: 200,
        private: [observer: self(), input_result: :final_then_fail]
      )

    assert_receive {:probe_initializing, _provider, _channel}
    assert_receive {:vxpipe_speech, ready}
    assert :ok = Session.ack(session, ready)
    tree = Session.tree(session)
    monitor = Process.monitor(tree)

    assert {:error, :closed} = Session.push_audio(session, <<0, 0>>)
    assert_receive {:probe_input, _provider}
    assert {:error, :closed} = Session.push_audio(session, <<0, 0>>)

    assert_receive {:vxpipe_speech, %Event{kind: :speech_started} = started}
    assert :ok = Session.ack(session, started)
    assert_receive {:vxpipe_speech, %Event{kind: :transcript} = transcript}
    assert transcript.text == "final evidence"
    assert :ok = Session.ack(session, transcript)
    assert_receive {:vxpipe_speech, %Event{kind: :turn_ended} = ended}
    assert ended.text == "final evidence"
    assert :ok = Session.ack(session, ended)
    assert_receive {:DOWN, ^monitor, :process, ^tree, _reason}, 500
  end

  test "provider failure bounds an unacknowledged final-event drain" do
    session =
      start_session(
        provider: SpeechSessionProbe,
        call_timeout: 30,
        private: [observer: self()]
      )

    assert_receive {:probe_initializing, provider, _channel}
    assert_receive {:vxpipe_speech, ready}
    assert :ok = Session.ack(session, ready)
    turn_ref = make_ref()
    assert :ok = GenServer.call(provider, {:emit, :speech_started, [turn_ref: turn_ref]})

    assert :ok =
             GenServer.call(
               provider,
               {:emit, :transcript, [turn_ref: turn_ref, text: "final evidence"]}
             )

    assert :ok =
             GenServer.call(
               provider,
               {:emit, :turn_ended,
                [
                  turn_ref: turn_ref,
                  text: "final evidence",
                  endpointing: :provider_gap,
                  audio_duration_ms: 10
                ]}
             )

    tree = Session.tree(session)
    monitor = Process.monitor(tree)
    Process.exit(provider, :provider_failed)
    assert_receive {:DOWN, ^monitor, :process, ^tree, _reason}, 500
  end

  test "events and process status hide text, audio and crash messages" do
    session = start_session(provider: MorseSession)
    assert_receive {:vxpipe_speech, ready}
    assert :ok = Session.ack(session, ready)
    assert {:ok, config} = Config.new()
    assert :ok = Session.push_audio(session, reference_pcm(@reference_runs, config))
    events = receive_turn(session, [])
    ended = List.last(events)
    refute inspect(ended) =~ "SOS 2"
    channel = Channel.address(session)
    refute inspect(:sys.get_status(Session.provider(session))) =~ "SOS"
    refute inspect(:sys.get_status(channel)) =~ "SOS"

    sentinel = "private-audio-transcript-secret"
    status = %{state: sentinel, message: sentinel, reason: sentinel, log: [sentinel]}
    refute inspect(MorseSession.format_status(status)) =~ sentinel
    refute inspect(Vxpipe.CallEngine.Speech.Channel.format_status(status)) =~ sentinel
  end

  test "event fields cannot bypass the channel's size and type bounds" do
    channel = :no_channel_needed_for_rejected_events

    for fields <- [
          [readiness: :initialized, turn_ref: "not-an-opaque-reference"],
          [readiness: :initialized, reason: "private-provider-error"],
          [readiness: :initialized, endpointing: "unbounded"],
          [readiness: :initialized, text: :binary.copy("x", 4_097)],
          [readiness: :initialized, provider_request_id: :binary.copy("x", 257)]
        ] do
      assert {:error, :invalid_event} = Event.emit(channel, :ready, fields)
    end
  end

  test "only the bound provider can publish semantic events" do
    session = start_session(provider: MorseSession)
    channel = Vxpipe.CallEngine.Speech.Channel.address(session)
    assert {:error, :unbound_producer} = Event.emit(channel, :ready, readiness: :initialized)
  end

  test "explicit close during startup removes the held provider" do
    {:ok, session, :starting} =
      begin_session(
        provider: SpeechSessionProbe,
        private: [observer: self(), hold_start?: true]
      )

    assert_receive {:probe_initializing, provider, _channel}
    monitor = Process.monitor(provider)
    assert :ok = Session.close(session)
    assert_receive {:DOWN, ^monitor, :process, ^provider, _reason}
    refute_received {:vxpipe_speech, _event}
  end

  test "supervisor status and child failure logs do not retain private initialization" do
    sentinel = "private-init-regression-sentinel"
    session = start_session(provider: MorseSession, private: [api_key: sentinel])

    refute inspect(:sys.get_status(Session.tree(session)),
             limit: :infinity,
             printable_limit: :infinity
           ) =~
             sentinel

    tree = Session.tree(session)
    monitor = Process.monitor(tree)

    logs =
      ExUnit.CaptureLog.capture_log(fn ->
        Process.exit(Session.provider(session), :provider_failed)
        assert_receive {:DOWN, ^monitor, :process, ^tree, _reason}
      end)

    refute logs =~ sentinel
  end

  test "public startup errors do not expose provider responses" do
    {:ok, session, :starting} =
      begin_session(
        provider: SpeechSessionProbe,
        private: [observer: self(), start_error: {:upstream_response, "private-error-sentinel"}]
      )

    assert_receive {:vxpipe_speech_closed, ^session, :initialization_failed}
  end

  test "owner loss before binding still bounds a provider that traps exits" do
    owner = start_supervised!({SpeechSessionOwner, self()})

    {:ok, session, :starting} =
      begin_session(
        provider: SpeechSessionProbe,
        owner: owner,
        start_timeout: 100,
        private: [observer: self(), trap_exits?: true, hold_before_bind?: true]
      )

    assert_receive {:probe_before_bind, provider, _channel}
    monitor = Process.monitor(provider)
    GenServer.stop(owner)
    assert_receive {:DOWN, ^monitor, :process, ^provider, _reason}, 1_000
    assert {:error, :closed} = Session.push_audio(session, <<0, 0>>)
  end

  defp begin_session(options) do
    scope =
      start_supervised!(Supervisor.child_spec({CapabilityTree, owner: self()}, id: make_ref()))

    Session.start(CapabilityTree.scope(scope), options)
  end

  defp start_session(options) do
    {:ok, session, :starting} = begin_session(options)
    owner = Keyword.get(options, :owner, self())

    if owner == self() do
      assert_receive {:vxpipe_speech, %Event{session: ^session, kind: :ready}} = message
      send(self(), message)
    else
      assert_receive {:speech_owner, ^owner,
                      {:vxpipe_speech, %Event{session: ^session, kind: :ready}}}
    end

    session
  end

  defp receive_turn(session, events) do
    assert_receive {:vxpipe_speech, %Event{session: ^session} = event}
    assert :ok = Session.ack(session, event)

    if event.kind == :turn_ended,
      do: Enum.reverse([event | events]),
      else: receive_turn(session, [event | events])
  end

  defp reference_pcm(runs, config) do
    runs
    |> Enum.map(fn
      {:tone, units} -> reference_tone(units * unit_samples(config), config)
      {:silence, units} -> :binary.copy(<<0, 0>>, units * unit_samples(config))
    end)
    |> IO.iodata_to_binary()
  end

  defp reference_tone(sample_count, config) do
    period = div(config.sample_rate, config.frequency_hz)
    half_period = max(div(period, 2), 1)

    for sample_index <- 0..(sample_count - 1), into: <<>> do
      sample = if rem(div(sample_index, half_period), 2) == 0, do: 3_000, else: -3_000
      <<sample::signed-little-16>>
    end
  end

  defp split_repeatedly(binary, sizes), do: split_repeatedly(binary, sizes, sizes, [])

  defp split_repeatedly(<<>>, _remaining_sizes, _all_sizes, chunks),
    do: Enum.reverse(chunks)

  defp split_repeatedly(binary, [], all_sizes, chunks),
    do: split_repeatedly(binary, all_sizes, all_sizes, chunks)

  defp split_repeatedly(binary, [size | sizes], all_sizes, chunks)
       when byte_size(binary) > size do
    <<chunk::binary-size(^size), rest::binary>> = binary
    split_repeatedly(rest, sizes, all_sizes, [chunk | chunks])
  end

  defp split_repeatedly(binary, _sizes, _all_sizes, chunks),
    do: Enum.reverse([binary | chunks])

  defp unit_samples(config), do: div(config.sample_rate * config.unit_duration_ms, 1_000)
end
