defmodule Vxpipe.CallEngine.Speech.HostedPlatformEventTest do
  use ExUnit.Case, async: true
  @moduletag :capture_log
  alias Vxpipe.CallEngine.Speech.{CapabilityTree, Event, Session}

  alias Vxpipe.CallEngine.{
    TestElevenLabsRealtimeAPI,
    TestElevenLabsRealtimeTransport,
    TestGoogleSTSTransport,
    TestGPTLiveTransport
  }

  alias Vxpipe.Providers.Google.{STS, STSSession}
  alias Vxpipe.Providers.OpenAI.{GPTLive, GPTLiveSession}
  alias Vxpipe.Providers.ElevenLabs.{Realtime, RealtimeSession}

  for response_start <- [false, true] do
    @opening_response_start response_start
    test "private host event with response-start #{@opening_response_start} never opens a caller turn" do
      native? = Keyword.fetch!([response_start?: @opening_response_start], :response_start?)
      {session, wire} = google(native?)
      assert_receive {:test_google_sts_control, ^wire, _setup}
      context = make_ref()
      options = if native?, do: [response_context: context], else: []
      input = Vxpipe.CallEngine.TestNativeDataRequest.response("untrusted")
      assert :ok = Session.platform_event(session, input, options)
      assert_receive {:test_google_sts_control, ^wire, payload}
      content = JSON.decode!(payload)["realtimeInput"]["text"]
      assert JSON.decode!(content) == JSON.decode!(input.content)

      assert_receive {:vxpipe_speech,
                      %Event{session: ^session, kind: :input_submitted} = submitted}

      assert :ok = Session.ack(session, submitted)

      unless native? do
        assert_receive {:vxpipe_speech,
                        %Event{session: ^session, kind: :platform_started} = event}

        assert :ok = Session.ack(session, event)
        assert {:ok, _} = Session.admit_output(session, event.turn_ref)
      end

      assert {:error, :busy} = Session.platform_event(session, input, options)

      TestGoogleSTSTransport.deliver_sync(
        wire,
        JSON.encode!(%{
          "serverContent" => %{
            "inputTranscription" => %{"text" => content},
            "outputTranscription" => %{"text" => "Your result is ready."},
            "modelTurn" => %{
              "parts" => [
                %{
                  "inlineData" => %{
                    "mimeType" => "audio/pcm;rate=24000",
                    "data" => Base.encode64(:binary.copy(<<1, 0>>, 480))
                  }
                }
              ]
            },
            "generationComplete" => true
          }
        })
      )

      if native? do
        started = event(session, :response_started)
        assert started.response_context == context
        assert {:ok, _} = Session.admit_output(session, started.turn_ref)
      end

      refute_received {:vxpipe_speech, %Event{kind: :turn_ended}}
      refute_received {:vxpipe_speech, %Event{kind: :input_transcript}}
    end
  end

  test "private event updates silent context and requests one reply on the original origin" do
    {session, wire} = openai()
    context = make_ref()
    input = Vxpipe.CallEngine.TestNativeDataRequest.response(String.duplicate("🟢", 1_025))
    assert :ok = Session.platform_event(session, input, response_context: context)
    refute_received {:vxpipe_speech, %Event{session: ^session, kind: :input_submitted}}
    assert JSON.decode!(private_context(wire, "")) == JSON.decode!(input.content)
    assert {:error, :busy} = Session.platform_event(session, input, response_context: context)
    refute_received {:test_gpt_live_control, ^wire, _}

    assert :ok =
             Session.push_audio(session, :binary.copy(<<0, 0>>, 480),
               response_context: make_ref()
             )

    TestGPTLiveTransport.deliver(wire, %{
      "type" => "session.output_audio.delta",
      "delta" => Base.encode64(:binary.copy(<<0, 16>>, 480))
    })

    assert_receive {:vxpipe_speech,
                    %Event{session: ^session, kind: :response_started, response_context: ^context}},
                   1_000

    refute_received {:vxpipe_speech, %Event{kind: :turn_ended}}
    refute_received {:vxpipe_speech, %Event{kind: :input_transcript}}
  end

  defp private_context(wire, content) do
    assert_receive {:test_gpt_live_control, ^wire, control}

    case control do
      %{"type" => "session.thinking.append", "content" => chunk} ->
        assert byte_size(chunk) in 1..2000
        assert String.valid?(chunk)
        private_context(wire, content <> chunk)

      %{"type" => "session.instructions.append", "content" => cue} ->
        assert cue =~ "private"
        refute cue =~ "🟢"
        content
    end
  end

  test "a private data event supplies structured context with one response and no caller turn" do
    {session, wire} = elevenlabs()
    context = make_ref()
    assert :ok = Session.push_audio(session, <<0, 0>>, response_context: context)
    assert_receive {:realtime_sent, ^wire, %{"type" => "input_audio_buffer.append"}}
    input = Vxpipe.CallEngine.TestNativeDataRequest.response()
    assert :ok = Session.platform_event(session, input, response_context: context)
    _ = event(session, :input_submitted)

    assert_receive {:realtime_sent, ^wire,
                    %{
                      "type" => "conversation.item.create",
                      "item" => %{
                        "role" => "system",
                        "content" => [%{"type" => "input_text", "text" => text}]
                      }
                    }}

    assert JSON.decode!(text) == JSON.decode!(input.content)

    assert_receive {:realtime_sent, ^wire,
                    %{
                      "type" => "response.create",
                      "response" => %{"metadata" => %{"vxpipe_response" => token}}
                    }}

    deliver(session, wire, %{
      "type" => "response.created",
      "response" => %{"id" => "result", "metadata" => %{"vxpipe_response" => token}}
    })

    deliver(session, wire, %{
      "type" => "response.output_audio.delta",
      "response_id" => "result",
      "delta" => "AQA="
    })

    assert event(session, :response_started).response_context == context
    refute_received {:vxpipe_speech, %Event{kind: :turn_ended}}
    refute_received {:vxpipe_speech, %Event{kind: :input_transcript}}
    assert {:error, :busy} = Session.platform_event(session, input, response_context: context)
    refute_received {:realtime_sent, _, _}
  end

  for response_start <- [false, true] do
    @response_start response_start
    test "background signal cannot indefinitely block a private reply, native=#{@response_start}" do
      {session, wire} = google(@response_start)
      assert_receive {:test_google_sts_control, ^wire, _setup}
      options = if @response_start, do: [response_context: make_ref()], else: []
      input = Vxpipe.CallEngine.TestNativeDataRequest.response()
      assert :ok = Session.push_audio(session, <<1, 0>>, options)
      assert :ok = Session.push_audio(session, <<0, 0>>, options)
      refute Session.input_quiescent?(session)
      assert :ok = Session.platform_event(session, input, options)
      _ = event(session, :input_submitted)
      assert_receive {:test_google_sts_control, ^wire, _}
      assert {:error, :busy} = Session.platform_event(session, input, options)
    end
  end

  for {status, expected} <- [
        {"IN_PROGRESS", {:error, :busy}},
        {"REQUIRES_ACTION", {:error, :busy}},
        {"IDLE", :ok}
      ] do
    @server_status status
    @expected expected
    test "background signal cannot override the last Gemini completion status #{@server_status}" do
      {session, wire} = google(true)
      assert_receive {:test_google_sts_control, ^wire, _setup}
      options = [response_context: make_ref()]
      input = Vxpipe.CallEngine.TestNativeDataRequest.response()
      assert :ok = Session.push_audio(session, <<0, 0>>, options)

      TestGoogleSTSTransport.deliver_sync(
        wire,
        JSON.encode!(%{
          "serverContent" => %{
            "turnComplete" => true,
            "interactionStatus" => @server_status
          }
        })
      )

      _ = :sys.get_state(Session.provider(session))
      assert :ok = Session.push_audio(session, <<1, 0>>, options)
      assert @expected == Session.platform_event(session, input, options)
    end
  end

  test "Gemini waits for classification of signal but never bypasses an open caller" do
    {session, wire} = google(true)
    assert_receive {:test_google_sts_control, ^wire, _setup}
    options = [response_context: make_ref()]
    input = Vxpipe.CallEngine.TestNativeDataRequest.response()
    assert :ok = Session.push_audio(session, <<255, 31>>, options)
    assert {:error, :busy} = Session.platform_event(session, input, options)

    TestGoogleSTSTransport.deliver_sync(
      wire,
      JSON.encode!(%{"voiceActivity" => %{"type" => "ACTIVITY_START"}})
    )

    _ = event(session, :speech_started)
    assert {:error, :busy} = Session.platform_event(session, input, options)
    refute_received {:test_google_sts_control, ^wire, _}
  end

  test "an ended Gemini caller still owns the pending model reply after signal expiry" do
    {session, wire} = google(true)
    assert_receive {:test_google_sts_control, ^wire, _setup}
    options = [response_context: make_ref()]
    input = Vxpipe.CallEngine.TestNativeDataRequest.response()
    assert :ok = Session.push_audio(session, <<255, 31>>, options)

    for message <- [
          %{"voiceActivity" => %{"type" => "ACTIVITY_START"}},
          %{"voiceActivity" => %{"type" => "ACTIVITY_END"}},
          %{"serverContent" => %{"inputTranscription" => %{"text" => "Please check"}}}
        ],
        do: TestGoogleSTSTransport.deliver_sync(wire, JSON.encode!(message))

    for kind <- [:speech_started, :turn_ended, :input_transcript], do: event(session, kind)

    :sys.replace_state(
      Session.provider(session),
      &%{&1 | signal_at: System.monotonic_time(:millisecond) - 1000}
    )

    assert {:error, :busy} = Session.platform_event(session, input, options)
    refute_received {:test_google_sts_control, ^wire, _}
  end

  for control <- ["external", "provider"] do
    @control control
    test "Gemini #{@control} completes a lookup without its own final when a separate recognizer owns the caller" do
      {session, wire} = google(true, @control)
      assert_receive {:test_google_sts_control, ^wire, _setup}
      options = [response_context: make_ref()]
      input = Vxpipe.CallEngine.TestNativeDataRequest.response()

      google_activity(@control, session, wire, :started, options)
      google_activity(@control, session, wire, :ended, options)
      caller = event(session, :turn_ended)
      assert {:error, :busy} = Session.platform_event(session, input, options)

      google_frame(session, wire, %{
        "serverContent" => %{"turnComplete" => true, "interactionStatus" => "IDLE"}
      })

      # An absent unselected transcript must still fence an origin change.
      assert {:error, :busy} =
               Session.platform_event(session, input, response_context: make_ref())

      refute_received {:test_google_sts_control, ^wire, _}
      assert :ok = Session.platform_event(session, input, options)
      assert_receive {:test_google_sts_control, ^wire, payload}
      content = JSON.decode!(payload)["realtimeInput"]["text"]
      assert JSON.decode!(content) == JSON.decode!(input.content)
      _ = event(session, :input_submitted)
      assert {:error, :busy} = Session.platform_event(session, input, options)

      for text <- [content, "Please check"] do
        google_frame(session, wire, %{
          "serverContent" => %{"inputTranscription" => %{"text" => text}}
        })
      end

      final = event(session, :input_transcript)
      assert final.turn_ref == caller.turn_ref
      assert final.text == "Please check"
      refute_received {:vxpipe_speech, %Event{session: ^session, kind: :input_transcript}}
    end
  end

  defp google_activity("external", session, wire, boundary, options) do
    assert :ok = Session.input_activity(session, boundary, options)
    assert_receive {:test_google_sts_control, ^wire, _activity}
  end

  defp google_activity("provider", session, wire, boundary, options) do
    if boundary == :started, do: assert(:ok = Session.push_audio(session, <<0, 0>>, options))
    kind = if boundary == :started, do: "ACTIVITY_START", else: "ACTIVITY_END"
    google_frame(session, wire, %{"voiceActivity" => %{"type" => kind}})
    if boundary == :started, do: event(session, :speech_started)
  end

  @tag :private_recovery
  test "a resumed Google allocation never resubmits the private data or attributes its echo to the caller" do
    {session, wire} = google(true)
    assert_receive {:test_google_sts_control, ^wire, _setup}
    context = make_ref()
    input = Vxpipe.CallEngine.TestNativeDataRequest.response("private-reference")
    assert :ok = Session.platform_event(session, input, response_context: context)
    _ = event(session, :input_submitted)
    assert_receive {:test_google_sts_control, ^wire, payload}
    assert JSON.decode!(payload)["realtimeInput"]["text"] == input.content

    google_frame(session, wire, %{
      "serverContent" => %{
        "modelTurn" => %{
          "parts" => [
            %{
              "inlineData" => %{
                "mimeType" => "audio/pcm;rate=24000",
                "data" => Base.encode64(:binary.copy(<<1, 0>>, 480))
              }
            }
          ]
        },
        "outputTranscription" => %{"text" => "Ready"},
        "generationComplete" => true
      }
    })

    started = event(session, :response_started)
    assert started.response_context == context
    assert {:ok, output} = Session.admit_output(session, started.turn_ref)
    assert event(session, :output_transcript).text == "Ready"
    assert_receive {:vxpipe_speech_audio, audio}, 1_000
    assert :ok = Session.ack_audio(session, audio)
    _ = event(session, :output_completed)

    google_frame(session, wire, %{
      "serverContent" => %{"turnComplete" => true, "interactionStatus" => "IDLE"}
    })

    assert :ok = Session.settle_output(session, output, 20)

    google_frame(session, wire, %{
      "sessionResumptionUpdate" => %{"resumable" => true, "newHandle" => "settled"}
    })

    TestGoogleSTSTransport.disconnect(wire)
    assert_receive {:test_google_sts_started, next, _}, 1_000
    assert_receive {:test_google_sts_control, ^next, setup}
    assert JSON.decode!(setup)["setup"]["sessionResumption"]["handle"] == "settled"
    refute setup =~ "private-reference"
    google_frame(session, next, %{"setupComplete" => %{}})
    google_frame(session, next, %{"voiceActivity" => %{"type" => "ACTIVITY_START"}})
    _ = event(session, :speech_started)

    google_frame(session, next, %{
      "serverContent" => %{"inputTranscription" => %{"text" => input.content}}
    })

    google_frame(session, next, %{
      "serverContent" => %{"inputTranscription" => %{"text" => "Hello"}}
    })

    assert event(session, :input_transcript).text == "Hello"
    refute_received {:vxpipe_speech, %Event{kind: :input_transcript}}
    refute_received {:vxpipe_speech, %Event{kind: :input_submitted}}
    refute_received {:test_google_sts_control, ^next, _}
  end

  @tag :private_recovery
  test "an unresolved private turn cannot be replayed on an earlier Google checkpoint" do
    {session, wire} = google(true)
    monitor = Process.monitor(Session.tree(session))
    assert_receive {:test_google_sts_control, ^wire, _setup}

    google_frame(session, wire, %{
      "sessionResumptionUpdate" => %{"resumable" => true, "newHandle" => "before"}
    })

    input = Vxpipe.CallEngine.TestNativeDataRequest.response("private-reference")
    assert :ok = Session.platform_event(session, input, response_context: make_ref())
    _ = event(session, :input_submitted)
    assert_receive {:test_google_sts_control, ^wire, _payload}
    TestGoogleSTSTransport.disconnect(wire)
    assert_receive {:DOWN, ^monitor, :process, _, _}, 1_000
    refute_received {:test_google_sts_started, _, _}
  end

  defp google_frame(session, wire, message) do
    TestGoogleSTSTransport.deliver_sync(wire, JSON.encode!(message))
    _ = :sys.get_state(Session.provider(session))
    :ok
  end

  test "a late Google echo cannot become caller evidence after microphone onset" do
    {session, wire} = google(true)
    assert_receive {:test_google_sts_control, ^wire, _setup}
    input = Vxpipe.CallEngine.TestNativeDataRequest.response("private-reference")
    assert :ok = Session.platform_event(session, input, response_context: make_ref())
    _ = event(session, :input_submitted)
    assert_receive {:test_google_sts_control, ^wire, payload}
    content = JSON.decode!(payload)["realtimeInput"]["text"]

    for message <- [
          %{"voiceActivity" => %{"type" => "ACTIVITY_START"}},
          %{
            "serverContent" => %{
              "interimInputTranscription" => %{"text" => String.trim_trailing(content, "}")}
            }
          },
          %{"serverContent" => %{"interimInputTranscription" => %{"text" => content}}},
          %{"serverContent" => %{"inputTranscription" => %{"text" => content}}},
          %{
            "serverContent" => %{"interimInputTranscription" => %{"text" => "private-reference"}}
          },
          %{"serverContent" => %{"interimInputTranscription" => %{"text" => "ref"}}},
          %{"serverContent" => %{"inputTranscription" => %{"text" => "reference"}}}
        ] do
      TestGoogleSTSTransport.deliver_sync(wire, JSON.encode!(message))
    end

    _ = event(session, :speech_started)
    assert event(session, :input_transcript).text == "reference"
    refute_received {:vxpipe_speech, %Event{kind: :input_transcript}}
  end

  test "unanswered caller input prevents a private reply from claiming the caller's burst" do
    {session, wire} = openai()
    context = make_ref()
    assert :ok = Session.push_audio(session, <<1, 0>>, response_context: context)

    TestGPTLiveTransport.deliver_sync(wire, %{
      "type" => "session.input_transcript.delta",
      "delta" => "Please check",
      "start_ms" => 0,
      "end_ms" => 100
    })

    for kind <- [:speech_started, :input_transcript], do: event(session, kind)
    provider = Session.provider(session)
    timer = :sys.get_state(provider).reply_timer
    send(provider, {:timeout, timer, :reply_window})

    assert :ok =
             Session.push_audio(session, :binary.copy(<<0, 0>>, 19_200),
               response_context: context
             )

    for kind <- [:input_transcript, :turn_ended], do: event(session, kind)
    input = Vxpipe.CallEngine.TestNativeDataRequest.response()
    assert {:error, :busy} = Session.platform_event(session, input, response_context: make_ref())
  end

  test "a real transcript takes over after a silent private turn" do
    {session, wire} = openai()
    input = Vxpipe.CallEngine.TestNativeDataRequest.response()
    assert :ok = Session.platform_event(session, input, response_context: make_ref())
    context = make_ref()
    assert :ok = Session.push_audio(session, <<1, 0>>, response_context: context)

    TestGPTLiveTransport.deliver_sync(wire, %{
      "type" => "session.input_transcript.delta",
      "delta" => "Please check",
      "start_ms" => 0,
      "end_ms" => 100
    })

    for kind <- [:speech_started, :input_transcript], do: event(session, kind)

    TestGPTLiveTransport.deliver_sync(wire, %{
      "type" => "session.output_audio.delta",
      "delta" => Base.encode64(:binary.copy(<<0, 16>>, 480))
    })

    assert event(session, :response_started).response_context == context
  end

  test "a caller taking over during a private delegation owns the reply" do
    {session, wire} = openai()
    input = Vxpipe.CallEngine.TestNativeDataRequest.response()
    assert :ok = Session.platform_event(session, input, response_context: make_ref())
    _ = private_context(wire, "")
    delegate(wire)
    call = event(session, :tool_call)
    context = make_ref()
    assert :ok = Session.push_audio(session, <<1, 0>>, response_context: context)

    TestGPTLiveTransport.deliver_sync(wire, %{
      "type" => "session.input_transcript.delta",
      "delta" => "Please check",
      "start_ms" => 0,
      "end_ms" => 100
    })

    for kind <- [:speech_started, :input_transcript], do: event(session, kind)

    complete(wire)

    assert :ok =
             Session.send_tool_result(session, call.call_ref, %{"ok" => true},
               response_context: make_ref()
             )

    assert_receive {:test_gpt_live_control, ^wire, %{"type" => "response.create"}}

    assert :ok =
             Session.push_audio(session, :binary.copy(<<0, 0>>, 19_200),
               response_context: make_ref()
             )

    for kind <- [:input_transcript, :turn_ended], do: event(session, kind)

    TestGPTLiveTransport.deliver_sync(wire, %{
      "type" => "session.output_audio.delta",
      "delta" => Base.encode64(:binary.copy(<<0, 16>>, 480))
    })

    assert event(session, :response_started).response_context == context
  end

  test "a private turn without a burst eventually admits another status" do
    {session, _} = openai()
    input = Vxpipe.CallEngine.TestNativeDataRequest.response()
    assert :ok = Session.platform_event(session, input, response_context: make_ref())
    provider = Session.provider(session)
    assert %{reply_timer: timer} = :sys.get_state(provider)
    assert is_reference(timer)
    send(provider, {:timeout, make_ref(), :reply_window})
    assert {:error, :busy} = Session.platform_event(session, input, response_context: make_ref())
    send(provider, {:timeout, timer, :reply_window})
    assert :ok = Session.platform_event(session, input, response_context: make_ref())
  end

  test "a delegation awaiting a tool prevents a private continuation" do
    {session, wire} = openai()
    context = make_ref()
    assert :ok = Session.push_audio(session, <<1, 0>>, response_context: context)
    delegate(wire)
    assert event(session, :tool_call).response_context == context
    input = Vxpipe.CallEngine.TestNativeDataRequest.response()
    assert {:error, :busy} = Session.platform_event(session, input, response_context: make_ref())
  end

  test "a private tool-only reply preserves its origin through trailing silence" do
    {session, wire} = openai()
    context = make_ref()
    input = Vxpipe.CallEngine.TestNativeDataRequest.response()
    assert :ok = Session.platform_event(session, input, response_context: context)
    _ = private_context(wire, "")
    assert :ok = Session.push_audio(session, <<0, 0>>, response_context: make_ref())
    delegate(wire)
    assert event(session, :tool_call).response_context == context
  end

  for completed_first? <- [true, false] do
    @completed_first completed_first?
    test "delegated result owns the reply with completion before result=#{@completed_first}" do
      {session, wire} = openai()
      input = Vxpipe.CallEngine.TestNativeDataRequest.response()
      assert :ok = Session.platform_event(session, input, response_context: make_ref())
      _ = private_context(wire, "")
      delegate(wire)
      call = event(session, :tool_call)
      result = make_ref()
      if @completed_first, do: complete(wire)

      assert :ok =
               Session.send_tool_result(session, call.call_ref, %{"ok" => true},
                 response_context: result
               )

      assert :ok = Session.push_audio(session, <<0, 0>>, response_context: make_ref())
      unless @completed_first, do: complete(wire)
      assert_receive {:test_gpt_live_control, ^wire, %{"type" => "response.create"}}

      assert {:error, :busy} =
               Session.platform_event(session, input, response_context: make_ref())

      TestGPTLiveTransport.deliver_sync(wire, %{
        "type" => "session.output_audio.delta",
        "delta" => Base.encode64(:binary.copy(<<0, 16>>, 480))
      })

      assert event(session, :response_started).response_context == result
    end
  end

  defp complete(wire) do
    TestGPTLiveTransport.deliver_sync(wire, %{
      "type" => "response.event",
      "delegation_id" => "d1",
      "event" => %{"type" => "response.completed", "response" => %{"id" => "r1"}}
    })
  end

  defp delegate(wire) do
    TestGPTLiveTransport.deliver_sync(wire, %{
      "type" => "session.delegation.created",
      "delegation" => %{"id" => "d1", "target" => "responses", "response_id" => "r1"}
    })

    TestGPTLiveTransport.deliver_sync(wire, %{
      "type" => "response.event",
      "delegation_id" => "d1",
      "event" => %{
        "type" => "response.output_item.done",
        "item" => %{
          "type" => "function_call",
          "status" => "completed",
          "call_id" => "call",
          "name" => "echo",
          "arguments" => "{}"
        }
      }
    })
  end

  test "comfort noise alone does not starve private ElevenLabs replies" do
    {session, wire} = elevenlabs()
    context = make_ref()
    noise = :binary.copy(<<1, 0, 254, 255>>, 240)
    assert :ok = Session.push_audio(session, noise, response_context: context)
    assert_receive {:realtime_sent, ^wire, %{"type" => "input_audio_buffer.append"}}
    input = Vxpipe.CallEngine.TestNativeDataRequest.response()
    assert :ok = Session.platform_event(session, input, response_context: context)
    _ = event(session, :input_submitted)
    assert_receive {:realtime_sent, ^wire, %{"type" => "response.create"}}
  end

  test "continuous above-floor noise cannot defer private input forever without server onset" do
    {session, wire} = elevenlabs()
    context = make_ref()
    noise = :binary.copy(<<145, 0, 110, 255>>, 240)
    assert :ok = Session.push_audio(session, noise, response_context: context)
    assert_receive {:realtime_sent, ^wire, %{"type" => "input_audio_buffer.append"}}
    input = Vxpipe.CallEngine.TestNativeDataRequest.response()
    assert {:error, :busy} = Session.platform_event(session, input, response_context: context)

    :sys.replace_state(
      Session.provider(session),
      &Map.put(&1, :signal_started_at, System.monotonic_time(:millisecond) - 3000)
    )

    assert :ok = Session.push_audio(session, noise, response_context: context)
    assert :ok = Session.platform_event(session, input, response_context: context)
    _ = event(session, :input_submitted)
    assert_receive {:realtime_sent, ^wire, %{"type" => "response.create"}}
  end

  test "ElevenLabs refuses a private continuation while buffered audio may contain speech" do
    {session, wire} = elevenlabs()
    context = make_ref()

    for pcm <- [<<9, 20>>, <<0, 0>>] do
      assert :ok = Session.push_audio(session, pcm, response_context: context)
      assert_receive {:realtime_sent, ^wire, %{"type" => "input_audio_buffer.append"}}
    end

    input = Vxpipe.CallEngine.TestNativeDataRequest.response()
    assert {:error, :busy} = Session.platform_event(session, input, response_context: context)
    refute_received {:realtime_sent, _, _}
  end

  defp google(native?, control \\ "provider") do
    options = [model: "gemini-3.8-live", voice: "Kore", turn_control: control]
    {:ok, config} = STS.new([api_key: "synthetic"] ++ options)

    session =
      start_provider(
        STSSession,
        [response_start?: native?] ++ options,
        config,
        TestGoogleSTSTransport,
        []
      )

    assert_receive {:test_google_sts_started, wire, _connection}, 5_000
    TestGoogleSTSTransport.deliver(wire, JSON.encode!(%{"setupComplete" => %{}}))
    _ = event(session, :ready)
    {session, wire}
  end

  defp openai do
    options = [backend_model: "gpt-5.6"]
    {:ok, config} = GPTLive.new([api_key: "synthetic"] ++ options)

    session =
      start_provider(GPTLiveSession, options, config, TestGPTLiveTransport, output_gap_ms: 80)

    assert_receive {:test_gpt_live_started, wire, _}, 1_000
    assert_receive {:test_gpt_live_control, ^wire, %{"type" => "session.start"}}, 1_000

    TestGPTLiveTransport.deliver(wire, %{"type" => "session.started", "session" => %{"id" => "s"}})

    _ = event(session, :ready)
    {session, wire}
  end

  defp elevenlabs do
    {:ok, config} = Realtime.new(api_key: "synthetic")

    session =
      start_provider(RealtimeSession, [], config, TestElevenLabsRealtimeTransport,
        api_module: TestElevenLabsRealtimeAPI
      )

    assert_receive {:realtime_wire, wire}, 5_000
    deliver(session, wire, %{"type" => "session.created", "session" => Realtime.session(config)})
    _ = event(session, :ready)
    {session, wire}
  end

  defp start_provider(provider, options, config, wire, extra) do
    scope =
      start_supervised!(Supervisor.child_spec({CapabilityTree, owner: self()}, id: make_ref()))

    {:ok, session, :starting} =
      Session.start(CapabilityTree.scope(scope),
        provider: provider,
        options: options,
        private: [config: config, wire_module: wire, wire_options: [observer: self()]] ++ extra,
        owner: self()
      )

    session
  end

  defp deliver(session, wire, message) do
    :ok = TestElevenLabsRealtimeTransport.deliver(wire, message)
    _ = :sys.get_state(Session.provider(session))
    :ok
  end

  defp event(session, kind) do
    assert_receive {:vxpipe_speech, %Event{session: ^session, kind: ^kind} = event}, 1_000
    assert :ok = Session.ack(session, event)
    event
  end
end
