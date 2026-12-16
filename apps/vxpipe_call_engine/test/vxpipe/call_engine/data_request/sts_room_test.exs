defmodule Vxpipe.CallEngine.DataRequest.STSRoomTest do
  use ExUnit.Case, async: false
  alias Vxpipe.CallEngine.{CallInvocation, Flow, FlowCompiler}
  alias Vxpipe.CallEngine.Command.AttachConnection
  alias Vxpipe.CallEngine.{TestAudioOutputSink, TestCallStartup, TestTransferConnection}
  alias Vxpipe.Providers.MorseCode.{STSSession, DuplexSTSSession}
  alias Vxpipe.CallEngine.Event.{AgentTurnCompleted, ParticipantTranscription, TextOutput}
  alias Vxpipe.CallEngine.TestDataRequestVoice, as: Voice

  setup tags do
    original = Application.fetch_env!(:vxpipe_call_engine, Vxpipe.CallEngine.Application)

    Application.put_env(
      :vxpipe_call_engine,
      Vxpipe.CallEngine.Application,
      Keyword.put(original, :speech_to_speech,
        providers: %{STSSession => [enabled: true], DuplexSTSSession => [enabled: true]}
      )
    )

    on_exit(fn ->
      Application.put_env(:vxpipe_call_engine, Vxpipe.CallEngine.Application, original)
    end)

    plan = compile_plan(tags[:model] || "morse")
    caller = Map.fetch!(plan.participants, plan.entry_caller)
    sink = start_supervised!({TestAudioOutputSink, observer: self()})
    assert {:ok, room} = TestCallStartup.start_call(plan)
    command = attach_command(plan, room, caller)
    track = %{track_id: "microphone", codec: :linear16, sample_rate: 16_000, channels: 1}
    assert {:ok, attachment} = TestTransferConnection.attach(command, sink, input_track: track)
    assert Map.has_key?(attachment, :speech_to_speech_input)
    assert attachment.media_ingress == nil
    TestCallStartup.await_ready(plan.room_id, sink)

    ctx = Voice.context(plan, room, caller, command.connection_id) |> Map.put(:sink, sink)
    if tags[:waiting], do: ctx, else: Voice.request(ctx)
  end

  @tag waiting: true
  test "the room holds native input through settlement and releases it on the same allocation",
       ctx do
    alias Vxpipe.CallEngine.Capability.SpeechToSpeech
    alias Vxpipe.CallEngine.RoomAuthority.DataWait
    cap = :sys.get_state(ctx.authority).speech_to_speech_capability.pid
    assert {:dispatch, attempt} = DataWait.request(ctx.context)
    assert {:error, :held} = SpeechToSpeech.push_text(cap, "WAIT")
    assert {:ok, _} = Voice.respond(Map.put(ctx, :id, attempt.id))
    assert_receive {:test_audio_output_finish, _, _}, 2_000
    finish(ctx.sink, "DATA READY")
    assert :ok = SpeechToSpeech.push_text(cap, "HI")
    assert_receive {:test_audio_output_finish, _, _}, 2_000
    finish(ctx.sink, "RECEIVED HI")
  end

  for {outcome, reply} <- [{true, "DATA READY"}, {false, "REJECTED"}] do
    @outcome outcome
    @reply reply
    test "native speech receives a single private decision with success=#{@outcome}", ctx do
      ctx = put_in(ctx.values["crm"]["found"], @outcome)
      assert {:ok, %{queued_at: nil}} = Voice.respond(ctx)
      assert_receive {:test_audio_output_finish, _, _}, 2_000
      assert {:ok, %{queued_at: %DateTime{}} = queued} = Voice.respond(ctx)
      assert {:ok, ^queued} = Voice.respond(ctx)
      finish(ctx.sink, @reply)
      refute_received {:vxpipe_event, %ParticipantTranscription{}}
      refute_received {:test_audio_output_finish, _, _}
      refute_received {:vxpipe_event, %TextOutput{}}
    end
  end

  test "a live update waits for the current native playout to finish", ctx do
    alias Vxpipe.CallEngine.Capability.SpeechToSpeech
    capability = :sys.get_state(ctx.authority).speech_to_speech_capability.pid
    assert :ok = SpeechToSpeech.push_text(capability, "HI")
    assert_receive {:test_audio_output_finish, _, _}, 2_000
    assert {:ok, %{queued_at: nil} = pending} = Voice.respond(ctx)
    assert {:ok, ^pending} = Voice.respond(ctx)
    refute_received {:test_audio_output_finish, _, _}
    finish(ctx.sink, "RECEIVED HI")
    assert_receive {:test_audio_output_finish, _, _}, 2_000
    finish(ctx.sink, "DATA READY")
    assert {:ok, %{queued_at: %DateTime{}}} = Voice.respond(ctx)
    refute_received {:test_audio_output_finish, _, _}
  end

  @tag model: "morse-duplex"
  test "a continuous speech session receives a single private reply on its allocation", ctx do
    assert {:ok, %{queued_at: nil}} = Voice.respond(ctx)
    assert_receive {:test_audio_output_finish, _, _}, 15_000
    finish(ctx.sink, "DATA READY")
    assert {:ok, %{queued_at: %DateTime{}}} = Voice.respond(ctx)
    refute_received {:vxpipe_event, %ParticipantTranscription{}}
    refute_received {:test_audio_output_finish, _, _}
  end

  test "a racing native reply defers accepted input and the room resumes it once", ctx do
    capability = :sys.get_state(ctx.authority).speech_to_speech_capability.pid
    :ok = :sys.suspend(capability)

    request =
      try do
        request = :gen_server.send_request(capability, {:push_text, "HI"})
        assert {:ok, %{queued_at: nil}} = Voice.respond(ctx)
        assert {_, ^capability, _} = :sys.get_state(ctx.authority).data_dispatch
        request
      after
        :ok = :sys.resume(capability)
      end

    assert {:reply, :ok} = :gen_server.wait_response(request, 1_000)
    assert_receive {:test_audio_output_finish, _, _}, 2_000
    assert {:ok, %{queued_at: %DateTime{}} = accepted} = Voice.respond(ctx)
    finish(ctx.sink, "RECEIVED HI")
    assert_receive {:test_audio_output_finish, _, _}, 2_000
    finish(ctx.sink, "DATA READY")
    assert {:ok, ^accepted} = Voice.respond(ctx)
    refute_received {:test_audio_output_finish, _, _}
  end

  defp finish(sink, expected) do
    duration = duration_ms(sink, 0)
    assert duration > 0
    :ok = TestAudioOutputSink.playback_progress(sink, duration, duration)
    :ok = TestAudioOutputSink.playback_completed(sink)
    assert_receive {:vxpipe_event, %TextOutput{text: ^expected, will_be_spoken: true}}, 1_000
    assert_receive {:vxpipe_event, %AgentTurnCompleted{}}, 1_000
  end

  defp duration_ms(sink, bytes) do
    receive do
      {:test_audio_output, ^sink, frame} ->
        duration_ms(sink, bytes + byte_size(frame.payload))
    after
      0 -> div(bytes * 1_000, 16_000 * 2)
    end
  end

  defp attach_command(plan, room, caller) do
    {:ok, command} =
      AttachConnection.new(
        tenant_id: plan.tenant_id,
        actor_id: plan.actor_id,
        room_id: plan.room_id,
        incarnation_id: room.incarnation_id,
        participant_id: caller.participant_id,
        connection_id: "sts-connection-#{System.unique_integer([:positive])}",
        deadline: DateTime.add(DateTime.utc_now(), 5, :second)
      )

    command
  end

  defp compile_plan(model) do
    source = %{
      schema_version: Flow.schema_version(),
      wait_sounds: %{call_setup: nil},
      incoming_call: %{caller: "caller", handled_by: "assistant"},
      defaults: %{model_type: "speech_to_speech", capabilities: %{}},
      call_variables: %{sections: Voice.sections()},
      participants: %{
        "caller" => %{
          type: "human",
          connection: %{service: "web", mode: "receive", admission: "start_call"}
        },
        "assistant" => %{
          type: "agent",
          prompt: "Reply using Morse speech.",
          first_message: %{mode: "wait_for_input"},
          tools: Voice.tools(%{}),
          variable_permissions: %{"crm" => ["read"]},
          transfers: [],
          capabilities: %{
            speech_to_speech: %{provider: "morse", model: model, options: %{unit_duration_ms: 60}}
          }
        }
      }
    }

    assert {:ok, spec} = Flow.new(source, resource_id: "sts-room", revision: 1)

    assert {:ok, invocation} =
             CallInvocation.new(
               %{flow: %{id: "sts-room", revision: 1}, transport: %{type: "web"}},
               tenant_id: "tenant-sts-room",
               actor_id: "actor-sts-room"
             )

    assert {:ok, plan} = FlowCompiler.compile(spec, invocation, %{host_tools: %{}})
    Voice.pin(plan, spec)
  end
end
