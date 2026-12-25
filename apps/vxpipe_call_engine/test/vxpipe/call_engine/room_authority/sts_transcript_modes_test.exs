defmodule Vxpipe.CallEngine.RoomAuthority.STSTranscriptModesTest do
  use ExUnit.Case, async: false

  alias Vxpipe.CallEngine

  alias Vxpipe.CallEngine.{
    CallInvocation,
    FlowDefinition,
    FlowDefinitionCompiler,
    ParticipantCapabilitySupervisor
  }

  alias Vxpipe.CallEngine.Command.AttachConnection

  alias Vxpipe.CallEngine.Event.{
    AgentSpeechStarted,
    AgentTurnCompleted,
    AgentTurnInterrupted,
    ParticipantTranscription,
    ParticipantTurnCompleted,
    ParticipantTurnStarted,
    TextOutput,
    ToolCallStarted,
    ToolCallCompleted
  }

  alias Vxpipe.CallEngine.Media.{AudioFrame, STSIngress}
  alias Vxpipe.CallEngine.MediaPolicy.Authority, as: MediaPolicyAuthority
  alias Vxpipe.CallEngine.MediaPolicy.Snapshot
  alias Vxpipe.CallEngine.Capability.SpeechToText
  alias Vxpipe.CallEngine.Provider.MorseCode.{Config, Decoder, Encoder}
  alias Vxpipe.CallEngine.Provider.SpeechToText.Signal
  alias Vxpipe.CallEngine.RoomAuthority.SpeechToSpeech
  alias Vxpipe.CallEngine.RoomAuthority.DataWait
  alias Vxpipe.CallEngine.TestDataRequestVoice, as: Voice
  alias Vxpipe.CallEngine.RoomAuthority.SpeechToSpeech.ActivityControl
  alias Vxpipe.CallEngine.{TestAudioOutputSink, TestCallStartup, TestTransferConnection}
  alias Vxpipe.Providers.MorseCode.{STSSession, STTSession, DuplexSTSSession}
  alias Vxpipe.Providers.Google.STSSession, as: GoogleSTS
  alias Vxpipe.CallEngine.Speech.{Channel, Session, SessionTree}
  alias Vxpipe.CallEngine.TestGoogleSTSTransport

  @morse [unit_duration_ms: 20]
  @track %{track_id: "microphone", codec: :linear16, sample_rate: 16_000, channels: 1}

  setup do
    original = Application.fetch_env!(:vxpipe_call_engine, CallEngine.Application)

    settings =
      original
      |> Keyword.put(:speech_to_speech,
        providers: %{
          STSSession => [enabled: true],
          DuplexSTSSession => [enabled: true],
          GoogleSTS => [enabled: true]
        }
      )
      |> Keyword.put(:speech_to_text,
        providers: %{
          STTSession => [
            enabled: true,
            media_ingress: [
              maximum_frames: 25,
              maximum_bytes: 65_536,
              maximum_age_ms: 1_000,
              maximum_consecutive_overflows: 3
            ]
          ]
        }
      )

    Application.put_env(:vxpipe_call_engine, CallEngine.Application, settings)
    on_exit(fn -> Application.put_env(:vxpipe_call_engine, CallEngine.Application, original) end)
  end

  for human_stt? <- [false, true] do
    test "one native transcript round trip with human STT #{human_stt?}" do
      context = room(unquote(human_stt?))

      if unquote(human_stt?) do
        push_human_stt(context)
        assert_caller_text(context)
      else
        assert context.attachment.media_ingress == nil
      end

      push_sts(context)
      unless unquote(human_stt?), do: assert_caller_text(context)
      output = collect_output(context.sink, [])
      settle_and_assert_reply(context, output)
    end
  end

  test "provider-controlled room ignores a delayed caller signal from an old STT allocation" do
    context = room(true)
    state = :sys.get_state(context.authority)
    connection = Map.fetch!(state.connections, context.command.connection_id)
    stt = connection.speech_to_text.capability

    assert {:ok, %{allocation_generation: current_generation}} =
             SpeechToText.input_binding(stt)

    old_signal = %Signal{
      kind: :turn_started,
      provider_sequence: 100,
      allocation_generation: make_ref(),
      turn_ref: make_ref(),
      provider_turn_index: 0,
      policy_revision: :sys.get_state(stt).policy_revision,
      text: "OLD"
    }

    refute old_signal.allocation_generation == current_generation

    identity =
      Map.take(connection.attach_command, [
        :tenant_id,
        :room_id,
        :incarnation_id,
        :participant_id,
        :connection_id
      ])

    send(context.authority, {:vxpipe_stt_signal, stt, identity, old_signal})
    _ = :sys.get_state(context.authority)

    refute_received {:vxpipe_event, %ParticipantTurnStarted{}}
    refute_received {:vxpipe_event, %ParticipantTranscription{}}

    assert :sys.get_state(context.authority)
           |> Map.fetch!(:connections)
           |> Map.fetch!(context.command.connection_id)
           |> Map.fetch!(:speech_to_text)
           |> Map.fetch!(:turn) == nil
  end

  test "provider-controlled room retires and rebinds selected caller STT across a source cutover" do
    context = room(true, %{}, :morse, "provider", :no_transcripts, true)
    state = :sys.get_state(context.authority)
    connection = Map.fetch!(state.connections, context.command.connection_id)
    old_capability = connection.speech_to_text.capability
    old_ingress = connection.speech_to_text.ingress
    fixture = connection.pid

    assert {:ok, %{allocation_generation: old_generation}} =
             SpeechToText.input_binding(old_capability)

    privacy = Map.fetch!(state.participant_transfer_runtime.plan.participants, "privacy")

    # A transcript-interval change rotates the selected STT origin and asks the
    # room to cut its exact source connection over.
    assert {:ok, _policy} =
             MediaPolicyAuthority.admit(state.media_policy_authority, privacy.participant_id)

    assert_receive {:test_sts_source_hold, ^fixture, hold_scope}, 5_000
    assert hold_scope.attachment == connection.room_monitor

    # Policy installation can replace the STT binding before the room observes
    # its connected signal. A held cutover must still find that ready binding.
    assert {:ok, %{allocation_generation: fresh_generation}} =
             SpeechToText.input_binding(old_capability)

    assert fresh_generation != old_generation

    :sys.replace_state(context.authority, fn state ->
      cutover = %{state.source_cutover | fresh_stt?: false, stt_ready?: false}
      %{state | source_cutover: cutover}
    end)

    # Both input lanes are closed before the recognizer is retired.
    assert :closed == :sys.get_state(old_ingress).opening_input_admission
    assert :sys.get_state(context.ingress).open? == false

    receipt = %{
      attachment: hold_scope.attachment,
      token: hold_scope.token,
      receiver: self(),
      old_epoch: make_ref(),
      held_epoch: make_ref()
    }

    assert :ok = TestTransferConnection.complete_source_hold(fixture, {:ok, receipt})

    # The room retires the old recognizer, waits for the fresh ready generation,
    # and only then asks the source to arm.
    assert_receive {:test_sts_source_arm, ^fixture, arm_scope}, 5_000
    assert arm_scope.attachment == hold_scope.attachment
    assert arm_scope.token == hold_scope.token
    assert arm_scope.receipt == receipt
    assert is_reference(arm_scope.active_epoch)

    assert :ok =
             TestTransferConnection.complete_source_arm(fixture, {:ok, arm_scope.active_epoch})

    reopened =
      Enum.reduce_while(1..200, nil, fn _, _ ->
        state = :sys.get_state(context.authority)

        case state.speech_to_speech_capability do
          %{ingress: ingress, input_epoch: epoch}
          when is_pid(ingress) and is_reference(epoch) ->
            if state.source_cutover == nil,
              do: {:halt, state},
              else: {:cont, nil}

          _pending ->
            {:cont, nil}
        end
      end)

    assert is_map(reopened)

    fresh_connection = Map.fetch!(reopened.connections, context.command.connection_id)
    fresh_capability = fresh_connection.speech_to_text.capability
    fresh_ingress = fresh_connection.speech_to_text.ingress

    # A transcript-interval policy change replaces the capability's provider
    # session in place; the room waits for that fresh allocation before arming.
    assert fresh_ingress == old_ingress

    assert {:ok, %{allocation_generation: fresh_generation}} =
             SpeechToText.input_binding(fresh_capability)

    assert fresh_generation != old_generation
    assert :open == :sys.get_state(fresh_ingress).opening_input_admission
    assert :sys.get_state(fresh_ingress).source_epoch == arm_scope.active_epoch
    assert :sys.get_state(context.ingress).open? == true

    # A delayed signal from the retired generation cannot open a caller turn.
    old_signal = %Signal{
      kind: :turn_started,
      provider_sequence: 200,
      allocation_generation: old_generation,
      turn_ref: make_ref(),
      provider_turn_index: 0,
      policy_revision: :sys.get_state(old_capability).policy_revision,
      text: "OLD"
    }

    identity =
      Map.take(fresh_connection.attach_command, [
        :tenant_id,
        :room_id,
        :incarnation_id,
        :participant_id,
        :connection_id
      ])

    send(context.authority, {:vxpipe_stt_signal, old_capability, identity, old_signal})
    _ = :sys.get_state(context.authority)
    refute_received {:vxpipe_event, %ParticipantTurnStarted{}}

    # A fresh caller turn publishes exactly one caller pair and one agent reply.
    fresh =
      context
      |> Map.put(:attachment, TestTransferConnection.attachment(context.command))
      |> Map.put(:source_epoch, arm_scope.active_epoch)

    push_sts(fresh)
    push_selected_stt(fresh)
    assert_caller_text(context)
    output = collect_output(context.sink, [])
    settle_and_assert_reply(context, output)
  end

  for mode <- ["external", "hybrid"] do
    test "#{mode} source-control room completes a policy cutover through to a fresh reply" do
      context =
        room(true, %{}, :morse, unquote(mode), :no_transcripts, true)

      state = :sys.get_state(context.authority)
      connection = Map.fetch!(state.connections, context.command.connection_id)
      fixture = connection.pid

      agent = state.speech_to_speech_runtime.participant_id
      owner = Map.fetch!(state.participant_supervisors, agent)
      Vxpipe.CallEngine.SpeechOwnership.assert_sts(owner, context.capability)

      old_generation =
        case SpeechToText.input_binding(connection.speech_to_text.capability) do
          {:ok, %{allocation_generation: generation}} -> generation
        end

      privacy = Map.fetch!(state.participant_transfer_runtime.plan.participants, "privacy")

      assert {:ok, _policy} =
               MediaPolicyAuthority.admit(state.media_policy_authority, privacy.participant_id)

      assert_receive {:test_sts_source_hold, ^fixture, hold_scope}, 5_000

      # The ingress invalidation must win the retired-generation race even if
      # the STS capability reports its own rotation first.
      held = :sys.get_state(context.authority)
      assert held.source_cutover.old_stt_generation == old_generation

      receipt = %{
        attachment: hold_scope.attachment,
        token: hold_scope.token,
        receiver: self(),
        old_epoch: make_ref(),
        held_epoch: make_ref()
      }

      assert :ok = TestTransferConnection.complete_source_hold(fixture, {:ok, receipt})

      assert_receive {:test_sts_source_arm, ^fixture, arm_scope}, 10_000

      assert :ok =
               TestTransferConnection.complete_source_arm(fixture, {:ok, arm_scope.active_epoch})

      reopened =
        Enum.reduce_while(1..400, nil, fn _, _ ->
          s = :sys.get_state(context.authority)
          if s.source_cutover == nil, do: {:halt, s}, else: {:cont, nil}
        end)

      assert is_map(reopened), "#{unquote(mode)} cutover did not reopen"

      # External/hybrid retires and recreates the STS capability, so refresh
      # the capability and ingress handles before exercising the fresh reply.
      fresh_binding = reopened.speech_to_speech_capability

      refute fresh_binding.pid == context.capability
      assert Map.fetch!(reopened.participant_supervisors, agent) == owner
      Vxpipe.CallEngine.SpeechOwnership.assert_sts(owner, fresh_binding.pid)

      assert {:ok, %{allocation_generation: fresh_generation}} =
               SpeechToText.input_binding(connection.speech_to_text.capability)

      assert fresh_generation != old_generation

      fresh =
        context
        |> Map.put(:attachment, TestTransferConnection.attachment(context.command))
        |> Map.put(:source_epoch, arm_scope.active_epoch)
        |> Map.put(:capability, fresh_binding.pid)
        |> Map.put(:ingress, fresh_binding.ingress)

      push_sts(fresh)
      push_selected_stt(fresh)
      assert_caller_text(context)
      output = collect_output(context.sink, [])
      settle_and_assert_reply(%{context | capability: fresh.capability}, output)
    end
  end

  test "provider-controlled room fails closed on a mismatched source receipt" do
    context = room(true, %{}, :morse, "provider", :no_transcripts, true)
    state = :sys.get_state(context.authority)
    connection = Map.fetch!(state.connections, context.command.connection_id)
    old_ingress = connection.speech_to_text.ingress
    fixture = connection.pid
    capability_monitor = Process.monitor(context.capability)

    privacy = Map.fetch!(state.participant_transfer_runtime.plan.participants, "privacy")

    assert {:ok, _policy} =
             MediaPolicyAuthority.admit(state.media_policy_authority, privacy.participant_id)

    assert_receive {:test_sts_source_hold, ^fixture, hold_scope}, 5_000

    mismatched = %{
      attachment: hold_scope.attachment,
      token: make_ref(),
      receiver: self(),
      old_epoch: make_ref(),
      held_epoch: make_ref()
    }

    assert :ok = TestTransferConnection.complete_source_hold(fixture, {:ok, mismatched})

    failed = await_failed_cutover(context.authority)

    assert failed.source_cutover.phase == :failed
    assert failed.source_cutover.failure == :invalid_source_receipt
    assert failed.speech_to_speech_capability == nil
    assert :closed == :sys.get_state(old_ingress).opening_input_admission
    assert_receive {:DOWN, ^capability_monitor, :process, _, _}, 2_000

    # A late arm cannot reopen the closed lanes.
    refute_receive {:test_sts_source_arm, ^fixture, _}, 200
    assert :closed == :sys.get_state(old_ingress).opening_input_admission
  end

  test "provider-controlled room fails closed when the source rejects an arm" do
    context = room(true, %{}, :morse, "provider", :no_transcripts, true)
    state = :sys.get_state(context.authority)
    connection = Map.fetch!(state.connections, context.command.connection_id)
    old_ingress = connection.speech_to_text.ingress
    fixture = connection.pid
    capability_monitor = Process.monitor(context.capability)

    privacy = Map.fetch!(state.participant_transfer_runtime.plan.participants, "privacy")

    assert {:ok, _policy} =
             MediaPolicyAuthority.admit(state.media_policy_authority, privacy.participant_id)

    assert_receive {:test_sts_source_hold, ^fixture, hold_scope}, 5_000

    receipt = %{
      attachment: hold_scope.attachment,
      token: hold_scope.token,
      receiver: self(),
      old_epoch: make_ref(),
      held_epoch: make_ref()
    }

    assert :ok = TestTransferConnection.complete_source_hold(fixture, {:ok, receipt})

    # The source cutover owns a nine-second room deadline. Observe that bounded
    # transition before injecting rejection, as the successful cutover tests do.
    assert_receive {:test_sts_source_arm, ^fixture, arm_scope}, 10_000
    assert arm_scope.receipt == receipt

    assert :ok =
             TestTransferConnection.complete_source_arm(fixture, {:error, :deadline_elapsed})

    failed = await_failed_cutover(context.authority)

    assert failed.source_cutover.phase == :failed
    assert failed.source_cutover.failure == {:source_rejected, :deadline_elapsed}
    assert failed.speech_to_speech_capability == nil
    assert :closed == :sys.get_state(old_ingress).opening_input_admission
    assert_receive {:DOWN, ^capability_monitor, :process, _, _}, 2_000
  end

  test "provider-controlled room fails closed when the source connection dies during cutover" do
    context = room(true, %{}, :morse, "provider", :no_transcripts, true)
    state = :sys.get_state(context.authority)
    connection = Map.fetch!(state.connections, context.command.connection_id)
    old_ingress = connection.speech_to_text.ingress
    fixture = connection.pid
    capability_monitor = Process.monitor(context.capability)
    ingress_monitor = Process.monitor(old_ingress)

    privacy = Map.fetch!(state.participant_transfer_runtime.plan.participants, "privacy")

    assert {:ok, _policy} =
             MediaPolicyAuthority.admit(state.media_policy_authority, privacy.participant_id)

    assert_receive {:test_sts_source_hold, ^fixture, _hold_scope}, 5_000

    # The source dies before it acknowledges the hold; the owning tree tears
    # down and the cutover retires the allocation.
    Process.exit(fixture, :kill)

    failed = await_failed_cutover(context.authority)

    assert failed.source_cutover.failure == :connection_unavailable
    assert failed.speech_to_speech_capability == nil
    assert_receive {:DOWN, ^capability_monitor, :process, _, _}, 2_000
    assert_receive {:DOWN, ^ingress_monitor, :process, _, _}, 2_000
  end

  test "provider-controlled room fails closed when the source hold deadline elapses" do
    context = room(true, %{}, :morse, "provider", :no_transcripts, true)
    state = :sys.get_state(context.authority)
    connection = Map.fetch!(state.connections, context.command.connection_id)
    old_ingress = connection.speech_to_text.ingress
    fixture = connection.pid
    capability_monitor = Process.monitor(context.capability)

    privacy = Map.fetch!(state.participant_transfer_runtime.plan.participants, "privacy")

    assert {:ok, _policy} =
             MediaPolicyAuthority.admit(state.media_policy_authority, privacy.participant_id)

    assert_receive {:test_sts_source_hold, ^fixture, hold_scope}, 5_000

    # Deliver the room's own cutover deadline instead of waiting it out.
    send(context.authority, {:vxpipe_sts_source_cutover_timeout, hold_scope.token})

    failed = await_failed_cutover(context.authority)

    assert failed.source_cutover.failure == :deadline_elapsed
    assert failed.speech_to_speech_capability == nil
    assert_receive {:DOWN, ^capability_monitor, :process, _, _}, 2_000
    assert :closed == :sys.get_state(old_ingress).opening_input_admission

    # A late acknowledgement cannot reopen the closed lanes.
    receipt = %{
      attachment: hold_scope.attachment,
      token: hold_scope.token,
      receiver: self(),
      old_epoch: make_ref(),
      held_epoch: make_ref()
    }

    assert :ok = TestTransferConnection.complete_source_hold(fixture, {:ok, receipt})
    _ = :sys.get_state(context.authority)
    assert :closed == :sys.get_state(old_ingress).opening_input_admission
    assert :sys.get_state(context.authority).speech_to_speech_capability == nil
  end

  test "provider-controlled room defers arm while an overlapping transfer holds" do
    context = room(true, %{}, :morse, "provider", :no_transcripts, true)
    state = :sys.get_state(context.authority)
    connection = Map.fetch!(state.connections, context.command.connection_id)
    fixture = connection.pid

    privacy = Map.fetch!(state.participant_transfer_runtime.plan.participants, "privacy")

    assert {:ok, _policy} =
             MediaPolicyAuthority.admit(state.media_policy_authority, privacy.participant_id)

    assert_receive {:test_sts_source_hold, ^fixture, hold_scope}, 5_000

    # A transfer takes an independent hold while the policy cutover is in flight.
    :sys.replace_state(context.authority, &SpeechToSpeech.hold(&1, :transfer))

    receipt = %{
      attachment: hold_scope.attachment,
      token: hold_scope.token,
      receiver: self(),
      old_epoch: make_ref(),
      held_epoch: make_ref()
    }

    assert :ok = TestTransferConnection.complete_source_hold(fixture, {:ok, receipt})

    # The fresh STT generation becomes ready, but arm waits for the transfer.
    ready = await_cutover_held(context.authority)
    assert ready.source_cutover.phase == :held
    assert MapSet.member?(ready.source_cutover.holds, :transfer)
    assert ready.source_cutover.stt_ready?
    refute_receive {:test_sts_source_arm, ^fixture, _}, 300
    assert :sys.get_state(context.ingress).open? == false

    # Releasing the transfer lets the exact arm acknowledgement reopen input.
    :sys.replace_state(context.authority, &SpeechToSpeech.release/1)

    assert_receive {:test_sts_source_arm, ^fixture, arm_scope}, 5_000

    assert :ok =
             TestTransferConnection.complete_source_arm(fixture, {:ok, arm_scope.active_epoch})

    _reopened = await_cutover_state(context.authority, &is_nil(&1.source_cutover), "reopened")
    assert :sys.get_state(context.ingress).open? == true
  end

  defp await_cutover_held(authority) do
    await_cutover_state(
      authority,
      &match?(%{phase: :held, stt_ready?: true}, &1.source_cutover),
      "ready held"
    )
  end

  defp await_failed_cutover(authority) do
    await_cutover_state(authority, &match?(%{phase: :failed}, &1.source_cutover), "failed closed")
  end

  defp await_cutover_state(authority, ready?, label) do
    poll_cutover_state(authority, ready?, label, System.monotonic_time(:millisecond) + 5_000)
  end

  defp poll_cutover_state(authority, ready?, label, deadline) do
    state = :sys.get_state(authority)

    if ready?.(state) do
      state
    else
      remaining = deadline - System.monotonic_time(:millisecond)
      assert remaining > 0, "source cutover did not reach #{label} state within startup budget"

      receive do
      after
        min(10, remaining) -> poll_cutover_state(authority, ready?, label, deadline)
      end
    end
  end

  test "delayed human recognition onset cannot interrupt a newer provider-driven reply" do
    context = room(true)
    assert :ok = :sys.suspend(context.authority)

    output =
      try do
        push_human_stt(context)
        push_sts(context)
        collect_output(context.sink, [])
      after
        :sys.resume(context.authority)
      end

    assert_caller_text(context)
    _ = :sys.get_state(context.authority)
    refute_received {:test_audio_output_interrupt, _, _, _}
    refute_received {:vxpipe_event, %AgentTurnInterrupted{}}
    settle_and_assert_reply(context, output)
  end

  test "external room control waits for the selected human-STT end boundary" do
    context = room(true, %{}, :morse, "external")

    push_sts(context)
    refute_received {:test_audio_output_finish, _, _}

    push_human_stt(context)
    assert_caller_text(context)
    output = collect_output(context.sink, [])
    settle_and_assert_reply(context, output)
  end

  test "hybrid room control uses provider onset and the selected human-STT end" do
    context = room(true, %{}, :morse, "hybrid")

    push_sts(context)
    refute_received {:test_audio_output_finish, _, _}

    push_human_stt(context)
    assert_caller_text(context)
    output = collect_output(context.sink, [])
    settle_and_assert_reply(context, output)
  end

  for human_stt? <- [false, true] do
    test "recipient history captures one final caller message with human STT #{human_stt?}" do
      ctx = room(unquote(human_stt?), Voice.tools(%{}))

      if unquote(human_stt?) do
        push_human_stt(ctx)
        assert_caller_text(ctx)
      end

      push_sts(ctx)
      unless unquote(human_stt?), do: assert_caller_text(ctx)
      settle_and_assert_reply(ctx, collect_output(ctx.sink, []))
      assert {:dispatch, attempt} = DataWait.request(ctx.data.context)
      assert attempt.caller_messages == ["HI"]
    end
  end

  test "a disconnected caller cannot release a delayed external lookup" do
    ctx = %{native_turn: "pending", connection_id: "removed"}
    state = %{connections: %{}, sts_last_input: "pending", sts_caller_turns: %{}}

    assert {:reply, {:error, :forbidden}, ^state} =
             CallEngine.RoomAuthority.NativeInput.admit(state, ctx, {self(), make_ref()})
  end

  test "native lookup waits for the selected external recognizer to finish the open caller turn" do
    CallEngine.TestDataRequestHTTP.configure()
    ctx = room(true, Voice.tools(%{}))
    <<first::binary-size(6400), rest::binary>> = ctx.pcm
    push_selected_stt(%{ctx | pcm: first})
    assert_receive {:vxpipe_event, %ParticipantTurnStarted{}}, 2_000

    assert :ok =
             CallEngine.Capability.SpeechToSpeech.push_text(
               ctx.capability,
               "TOOL data_request {}"
             )

    assert_receive {:vxpipe_event, %ToolCallStarted{name: "data_request"}}, 1_000
    refute_receive {:vxpipe_event, %CallEngine.Event.ToolCallFailed{}}, 150
    assert :sys.get_state(ctx.data.writer).requests.attempts == %{}
    push_selected_stt(%{ctx | pcm: rest}, 1)
    assert_receive {:vxpipe_event, %ParticipantTurnCompleted{}}, 2_000
    assert_receive {:registered, worker, attempt}, 2_000
    assert attempt.caller_messages == ["HI"]
    send(worker, :registered)
    assert_receive {:sent, ^worker, _}
    send(worker, {:ack, 202})
    refute_received {:registered, _, _}
  end

  test "a hidden external final cannot release a pending native lookup" do
    CallEngine.TestDataRequestHTTP.configure()

    ctx =
      room(true, Voice.tools(%{}), :morse, "provider", false, false,
        media_policy: %{transcript_routes: %{"caller" => ["caller"]}}
      )

    <<first::binary-size(6400), rest::binary>> = ctx.pcm
    push_selected_stt(%{ctx | pcm: first})
    assert_receive {:vxpipe_event, %ParticipantTurnStarted{}}, 2_000

    assert :ok =
             CallEngine.Capability.SpeechToSpeech.push_text(
               ctx.capability,
               "TOOL data_request {}"
             )

    assert_receive {:vxpipe_event, %ToolCallStarted{name: "data_request"}}, 1_000
    refute_receive {:vxpipe_event, %CallEngine.Event.ToolCallFailed{}}, 150
    push_selected_stt(%{ctx | pcm: rest}, 1)
    assert_receive {:vxpipe_event, %ParticipantTurnCompleted{}}, 2_000
    assert_receive {:vxpipe_event, %CallEngine.Event.ToolCallFailed{}}, 2_000
    assert :sys.get_state(ctx.data.writer).requests.attempts == %{}
    refute_received {:registered, _, _}
  end

  test "an external transcript visible only to the caller stays out of the export" do
    ctx =
      room(true, Voice.tools(%{}), :morse, "provider", false, false,
        media_policy: %{transcript_routes: %{"caller" => ["caller"]}}
      )

    push_human_stt(ctx)
    assert_caller_text(ctx)
    assert {:dispatch, attempt} = DataWait.request(ctx.data.context)
    assert attempt.caller_messages == []
  end

  test "a continuous native decoder owns the caller before it has recognized a letter" do
    ctx = room(false, Voice.tools(%{}), :duplex)
    push_sts(%{ctx | pcm: binary_part(ctx.pcm, 0, 640)})
    assert :sys.get_state(ctx.provider).decoder.started?
    assert {:error, :forbidden} = DataWait.request(ctx.data.context)
    assert :sys.get_state(ctx.data.writer).requests.attempts == %{}
  end

  for mode <- ["hybrid", "external"], length <- [640, 6_400] do
    test "#{mode} open native input is authoritative at #{length} bytes before recognition" do
      ctx = room(true, Voice.tools(%{}), :morse, unquote(mode))
      push_sts(%{ctx | pcm: binary_part(ctx.pcm, 0, unquote(length))})
      assert is_reference(:sys.get_state(ctx.provider).input_turn)
      assert :sys.get_state(ctx.authority).sts_caller_turns == %{}
      assert {:error, :forbidden} = DataWait.request(ctx.data.context)
      assert :sys.get_state(ctx.data.writer).requests.attempts == %{}
    end
  end

  test "provider-controlled caller already speaking cannot lose the end of their turn" do
    ctx = room(false, Voice.tools(%{}))
    push_sts(%{ctx | pcm: binary_part(ctx.pcm, 0, 6_400)})
    assert_receive {:vxpipe_event, %ParticipantTurnStarted{}}, 1_000
    assert {:error, :forbidden} = DataWait.request(ctx.data.context)
    assert :sys.get_state(ctx.data.writer).requests.attempts == %{}
    push_sts(%{ctx | pcm: binary_part(ctx.pcm, 6_400, byte_size(ctx.pcm) - 6_400)}, 20)
    assert_receive {:vxpipe_event, %ParticipantTurnCompleted{}}, 1_000
  end

  for mode <- ["external", "hybrid"] do
    test "#{mode} held speech cannot start a recognizer turn after release" do
      ctx = room(true, Voice.tools(%{}), :morse, unquote(mode))
      assert {:dispatch, attempt} = DataWait.request(ctx.data.context)
      state = :sys.get_state(ctx.authority)
      stt = state.connections[ctx.command.connection_id].speech_to_text.capability
      :sys.suspend(stt)

      try do
        push_selected_stt(%{ctx | pcm: binary_part(ctx.pcm, 0, 6_400)})
        assert {:ok, _} = Voice.respond(Map.put(ctx.data, :id, attempt.id))
        _ = :sys.get_state(ctx.authority)
        # A backlogged recognizer may receive timing frames after release.
        # Only silence may have crossed the queue boundary.
        assert %{bytes: 6_400, timing?: true} =
                 :sys.get_state(ctx.attachment.media_ingress).in_flight
      after
        :sys.resume(stt)
      end

      assert_receive {:test_audio_output_finish, _, _}, 2_000
      refute_received {:vxpipe_event, %ParticipantTurnStarted{}}
    end

    for {unit_ms, audio} <- [{20, :held_speech}, {100, :held_speech}, {20, :paused}, {20, :early}] do
      test "#{mode} closes a delayed #{unit_ms} ms recognizer onset with #{audio} before the next utterance" do
        ctx =
          room(true, Voice.tools(%{}), :morse, unquote(mode), false, false,
            morse: [unit_duration_ms: unquote(unit_ms)]
          )

        stt =
          :sys.get_state(ctx.authority).connections[ctx.command.connection_id].speech_to_text.capability

        owner = self()
        token = make_ref()

        callback = fn key, event, _ ->
          case event do
            {:in, {:vxpipe_wait_activity, _, _, ref, boundary}} ->
              send(owner, {:wait_boundary, key, ref, boundary})

            _ ->
              :ok
          end

          key
        end

        :ok = :sys.install(ctx.capability, {callback, token})
        :sys.suspend(stt)

        attempt =
          try do
            push_selected_stt(%{ctx | pcm: binary_part(ctx.pcm, 0, 6_400)})
            assert {:dispatch, attempt} = DataWait.request(ctx.data.context)
            # Even the entire held gap can arrive before a slow recognizer
            # acknowledges the pre-hold onset.
            if unquote(audio) == :held_speech do
              remaining = binary_part(ctx.pcm, 6_400, byte_size(ctx.pcm) - 6_400)

              for {frame, seq} <-
                    Enum.with_index(for(<<packet::binary-size(320) <- remaining>>, do: packet), 1) do
                push_selected_stt(%{ctx | pcm: frame}, seq)
              end
            end

            attempt
          after
            :sys.resume(stt)
          end

        assert_receive {:wait_boundary, ^token, ref, :started}, 1_000

        if unquote(audio) == :early,
          do: assert({:ok, _} = Voice.respond(Map.put(ctx.data, :id, attempt.id)))

        assert_receive {:wait_boundary, ^token, ^ref, :ended}, 1_000
        assert :sys.get_state(ctx.capability).activity_admission == :idle
        :ok = :sys.remove(ctx.capability, callback)

        if unquote(audio) != :early,
          do: assert({:ok, _} = Voice.respond(Map.put(ctx.data, :id, attempt.id)))

        assert_receive {:test_audio_output_finish, _, _}, 2_000
        refute_received {:vxpipe_event, %ParticipantTurnStarted{}}
        refute_received {:vxpipe_event, %ParticipantTranscription{}}
        # Send the next utterance as 20 ms frames, including for slow Morse.
        for {pcm, seq} <-
              Enum.with_index(for(<<packet::binary-size(640) <- ctx.pcm>>, do: packet), 300) do
          push_selected_stt(%{ctx | pcm: pcm}, seq)

          if rem(seq, 5) == 4 do
            token = make_ref()
            send(ctx.attachment.media_ingress, {:stt_endpoint_barrier, self(), token})
            assert_receive {:stt_endpoint_drained, ^token}, 1_000
          end
        end

        assert_caller_text(ctx)
      end
    end

    test "#{mode} utterance crossing the wait boundary cannot delay or interrupt the decision" do
      ctx = room(true, Voice.tools(%{}), :morse, unquote(mode))
      assert {:dispatch, attempt} = DataWait.request(ctx.data.context)
      {signal, stt, identity} = send_lookup_onset(ctx)
      assert :sys.get_state(ctx.capability).activity_admission == :suppressed
      assert {:ok, :pending} = DataWait.request(%{ctx.data.context | tool_call_id: "duplicate"})
      assert {:ok, _} = Voice.respond(Map.put(ctx.data, :id, attempt.id))
      assert_receive {:test_audio_output_finish, _, _}, 2_000
      push_sts(%{ctx | pcm: binary_part(ctx.pcm, 0, 320)})
      refute :sys.get_state(ctx.provider).input_dirty?

      send(
        ctx.authority,
        {:vxpipe_stt_signal, stt, identity, %{signal | kind: :turn_ended, provider_sequence: 2}}
      )

      _ = :sys.get_state(ctx.authority)
      assert :sys.get_state(ctx.capability).activity_admission == :idle
      refute_received {:vxpipe_event, %ParticipantTurnStarted{}}
      refute_received {:vxpipe_event, %ParticipantTranscription{}}
      refute_received {:vxpipe_event, %AgentTurnInterrupted{}}
    end

    test "#{mode} a caller turn already admitted to the provider cannot overlap a new lookup" do
      ctx = room(true, Voice.tools(%{}), :morse, unquote(mode))
      send_lookup_onset(ctx)
      assert_receive {:vxpipe_event, %ParticipantTurnStarted{}}
      assert {:error, _} = DataWait.request(ctx.data.context)
      assert :sys.get_state(ctx.data.writer).requests.attempts == %{}
    end

    @tag :lookup_gap
    test "#{mode} retains a callback through a temporary loss of the native audio route" do
      ctx = room(true, Voice.tools(%{}), :morse, unquote(mode), :deny_audio)
      assert {:dispatch, attempt} = DataWait.request(ctx.data.context)
      request = Map.put(ctx.data, :id, attempt.id)
      state = :sys.get_state(ctx.authority)
      privacy = state.participant_transfer_runtime.plan.participants["privacy"]
      monitor = Process.monitor(ctx.capability)

      assert {:ok, _} =
               MediaPolicyAuthority.admit(state.media_policy_authority, privacy.participant_id)

      assert_receive {:DOWN, ^monitor, :process, _, _}, 2_000

      recovering = :sys.get_state(ctx.authority)
      assert recovering.speech_to_speech_capability == nil
      assert recovering.speech_to_speech_runtime.activation_id == attempt.activation_id
      assert {:ok, %{success: true, queued_at: nil} = pending} = Voice.respond(request)
      assert [%{notice: notice}] = :sys.get_state(ctx.authority).data_events
      assert notice.activation_id == attempt.activation_id
      assert {:ok, ^pending} = Voice.respond(request)
      refute_received {:test_audio_output_finish, _, _}

      assert {:ok, _} =
               MediaPolicyAuthority.leave(state.media_policy_authority, privacy.participant_id)

      assert_receive {:test_audio_output_finish, _, _}, 4_000
      restored = :sys.get_state(ctx.authority).speech_to_speech_capability
      assert restored.activation_id == attempt.activation_id
      refute restored.pid == ctx.capability
      assert {:ok, %{queued_at: %DateTime{}, global_revision: 1}} = Voice.respond(request)
      refute_received {:test_audio_output_finish, _, _}
    end

    @tag lookup_rebind: true
    test "#{mode} replacing a speaking allocation retires only its cue", _ do
      CallEngine.TestDataRequestHTTP.configure()
      ctx = room(true, Voice.tools(%{}), :morse, unquote(mode), :no_transcripts)

      assert :ok =
               CallEngine.Capability.SpeechToSpeech.push_text(
                 ctx.capability,
                 "TOOL data_request {}"
               )

      assert_receive {:registered, worker, attempt}, 1_000
      send(worker, :registered)
      assert_receive {:sent, ^worker, _}
      send(worker, {:ack, 202})
      assert_receive {:test_audio_output_finish, _, _}, 2_000
      monitor = Process.monitor(ctx.capability)
      state = :sys.get_state(ctx.authority)
      assert %{data_wait: %{cue: %{turn: {_, _}}}} = state
      stt = state.connections[ctx.command.connection_id].speech_to_text.capability
      assert {:ok, %{activity_origin: before}} = SpeechToText.input_binding(stt)
      privacy = state.participant_transfer_runtime.plan.participants["privacy"]

      assert {:ok, _} =
               MediaPolicyAuthority.admit(state.media_policy_authority, privacy.participant_id)

      await_new_stt_origin(stt, before.allocation_generation)
      rebound = recovered_sts_context(ctx, monitor)
      assert %{cue: nil, id: id} = :sys.get_state(ctx.authority).data_wait
      assert id == attempt.id

      assert {:error, :held} =
               CallEngine.Capability.SpeechToSpeech.push_text(rebound.capability, "HI")

      assert {:ok, _} = Voice.respond(Map.put(ctx.data, :id, attempt.id))
      assert_receive {:test_audio_output_finish, _, _}, 2_000
      refute_received {:test_audio_output, _, %{audio_scope: :private}}
    end

    test "#{mode} pending wait follows a same-activation policy reallocation" do
      ctx = room(true, Voice.tools(%{}), :morse, unquote(mode), :no_transcripts)
      assert {:dispatch, attempt} = DataWait.request(ctx.data.context)
      _ = send_lookup_onset(ctx)
      assert :sys.get_state(ctx.capability).activity_admission == :suppressed
      monitor = Process.monitor(ctx.capability)
      state = :sys.get_state(ctx.authority)
      stt = state.connections[ctx.command.connection_id].speech_to_text.capability
      assert {:ok, %{activity_origin: before}} = SpeechToText.input_binding(stt)
      privacy = state.participant_transfer_runtime.plan.participants["privacy"]

      assert {:ok, _} =
               MediaPolicyAuthority.admit(state.media_policy_authority, privacy.participant_id)

      await_new_stt_origin(stt, before.allocation_generation)
      rebound = recovered_sts_context(ctx, monitor)
      assert :sys.get_state(ctx.authority).speech_to_speech_capability.activity_turn == nil
      assert {:ok, :pending} = DataWait.request(%{ctx.data.context | tool_call_id: "duplicate"})

      assert {:error, :held} =
               CallEngine.Capability.SpeechToSpeech.push_text(rebound.capability, "HI")

      assert {:ok, _} = Voice.respond(Map.put(ctx.data, :id, attempt.id))
      assert_receive {:test_audio_output_finish, _, _}, 2_000
    end
  end

  defp send_lookup_onset(ctx) do
    state = :sys.get_state(ctx.authority)
    stt = state.connections[ctx.command.connection_id].speech_to_text.capability
    assert {:ok, %{activity_origin: origin, identity: identity}} = SpeechToText.input_binding(stt)

    signal = %Signal{
      kind: :turn_started,
      provider_sequence: 1,
      text: "HI",
      provider_turn_index: 0,
      policy_revision: :sys.get_state(stt).policy_revision,
      allocation_generation: origin.allocation_generation,
      turn_ref: make_ref(),
      audio_input_interval: origin.audio_input_interval,
      audio_output_interval: origin.audio_output_interval
    }

    send(ctx.authority, {:vxpipe_stt_signal, stt, identity, signal})
    _ = :sys.get_state(ctx.authority)
    {signal, stt, identity}
  end

  @tag :admission_review
  test "hybrid room suppresses the tail of an utterance started during a blocking tool" do
    context =
      room(true, %{"lifecycle" => %{type: "host", tool: "lifecycle"}}, :morse, "hybrid")

    assert {:ok, _} =
             Registry.register(
               CallEngine.RoomRegistry,
               {CallEngine.STSLifecycleTool, context.command.room_id},
               nil
             )

    assert :ok =
             CallEngine.Capability.SpeechToSpeech.push_text(
               context.capability,
               "TOOL lifecycle {}"
             )

    assert_receive {:host_started, worker, _}, 1_000
    state = :sys.get_state(context.authority)
    connection = Map.fetch!(state.connections, context.command.connection_id)

    assert {:ok, %{activity_origin: origin}} =
             SpeechToText.input_binding(connection.speech_to_text.capability)

    signal = %Signal{
      kind: :turn_started,
      provider_sequence: 1,
      allocation_generation: origin.allocation_generation,
      turn_ref: make_ref(),
      audio_input_interval: origin.audio_input_interval,
      audio_output_interval: origin.audio_output_interval
    }

    :sys.replace_state(
      context.authority,
      &ActivityControl.start(&1, context.command.connection_id, signal)
    )

    _ = :sys.get_state(context.capability)
    send(worker, :finish)
    assert_receive {:vxpipe_event, %ToolCallCompleted{name: "lifecycle"}}, 1_000
    _ = :sys.get_state(context.authority)

    <<pcm::binary-size(320), _rest::binary>> = context.pcm
    push_sts(%{context | pcm: pcm})
    refute :sys.get_state(context.provider).input_dirty?
    refute :sys.get_state(context.provider).external_started?

    :sys.replace_state(
      context.authority,
      &ActivityControl.finish(&1, context.command.connection_id, signal)
    )

    :sys.replace_state(
      context.authority,
      &ActivityControl.start(&1, context.command.connection_id, %{signal | turn_ref: make_ref()})
    )

    push_sts(%{context | pcm: pcm}, 1)
    assert :sys.get_state(context.provider).input_dirty?
    refute :sys.get_state(context.provider).external_started?
  end

  test "external room hold retires an idle STS allocation before old STT evidence can control a new epoch" do
    context = room(true, %{}, :morse, "external")
    before_hold = :sys.get_state(context.authority)
    connection = Map.fetch!(before_hold.connections, context.command.connection_id)
    stt = connection.speech_to_text.capability

    assert {:ok, %{activity_origin: %{allocation_generation: generation} = origin}} =
             SpeechToText.input_binding(stt)

    monitor = Process.monitor(context.capability)
    held = :sys.replace_state(context.authority, &SpeechToSpeech.hold/1)
    assert held.speech_to_speech_capability == nil
    assert_receive {:DOWN, ^monitor, :process, _, _reason}

    assert {:ok, %{activity_origin: %{allocation_generation: ^generation}}} =
             SpeechToText.input_binding(stt)

    released = :sys.replace_state(context.authority, &SpeechToSpeech.release/1)
    assert released.speech_to_speech_capability == nil

    delayed = %Signal{
      kind: :turn_started,
      provider_sequence: 1,
      allocation_generation: generation,
      turn_ref: make_ref(),
      audio_input_interval: origin.audio_input_interval,
      audio_output_interval: origin.audio_output_interval
    }

    assert ActivityControl.start(released, context.command.connection_id, delayed) == released
  end

  test "external room control rejects a stale STT allocation generation" do
    context = room(true, %{}, :morse, "external")
    state = :sys.get_state(context.authority)
    connection = Map.fetch!(state.connections, context.command.connection_id)

    assert {:ok, %{activity_origin: origin}} =
             SpeechToText.input_binding(connection.speech_to_text.capability)

    signal = %Signal{
      kind: :turn_started,
      provider_sequence: 1,
      allocation_generation: make_ref(),
      turn_ref: make_ref(),
      audio_input_interval: origin.audio_input_interval,
      audio_output_interval: origin.audio_output_interval
    }

    assert ActivityControl.start(state, context.command.connection_id, signal) == state
    assert :sys.get_state(context.provider).external_started? == false
  end

  test "a rejected current external boundary fails its STS allocation closed" do
    context = room(true, %{}, :morse, "external")
    state = :sys.get_state(context.authority)
    connection = Map.fetch!(state.connections, context.command.connection_id)

    assert {:ok, %{activity_origin: origin}} =
             SpeechToText.input_binding(connection.speech_to_text.capability)

    signal = %Signal{
      kind: :turn_started,
      provider_sequence: 1,
      allocation_generation: origin.allocation_generation,
      turn_ref: make_ref(),
      audio_input_interval: origin.audio_input_interval,
      audio_output_interval: origin.audio_output_interval
    }

    assert :ok = STSIngress.hold(context.ingress)
    monitor = Process.monitor(context.capability)
    next = ActivityControl.start(state, context.command.connection_id, signal)
    assert next.speech_to_speech_capability == nil
    assert_receive {:DOWN, ^monitor, :process, _, _reason}
  end

  test "a rejected matching external end fails its STS allocation closed" do
    context = room(true, %{}, :morse, "external")
    state = :sys.get_state(context.authority)
    connection = Map.fetch!(state.connections, context.command.connection_id)

    assert {:ok, %{activity_origin: origin}} =
             SpeechToText.input_binding(connection.speech_to_text.capability)

    signal = %Signal{
      kind: :turn_started,
      provider_sequence: 1,
      allocation_generation: origin.allocation_generation,
      turn_ref: make_ref(),
      audio_input_interval: origin.audio_input_interval,
      audio_output_interval: origin.audio_output_interval
    }

    started = ActivityControl.start(state, context.command.connection_id, signal)
    assert %{activity_turn: %{turn_ref: turn_ref}} = started.speech_to_speech_capability
    assert turn_ref == signal.turn_ref
    _ = :sys.get_state(context.capability)

    assert :ok = STSIngress.hold(context.ingress)
    monitor = Process.monitor(context.capability)
    finished = ActivityControl.finish(started, context.command.connection_id, signal)
    assert finished.speech_to_speech_capability == nil
    assert_receive {:DOWN, ^monitor, :process, _, _reason}
  end

  for mode <- ["external", "hybrid"], delayed? <- [false, true] do
    test "#{mode} activity survives STT replacement with delayed onset #{delayed?}" do
      context = room(true, %{}, :morse, unquote(mode), true)
      assert {:ok, old_pcm} = Encoder.encode(context.config, "NO")
      state = :sys.get_state(context.authority)
      connection = Map.fetch!(state.connections, context.command.connection_id)
      stt = connection.speech_to_text.capability

      assert {:ok, %{activity_origin: before, identity: identity}} =
               SpeechToText.input_binding(stt)

      monitor = Process.monitor(context.capability)

      if unquote(delayed?), do: :sys.suspend(context.authority)

      old_turn_ref =
        try do
          push_selected_stt(%{context | pcm: binary_part(context.pcm, 0, 6_400)})
          push_sts(%{context | pcm: old_pcm})
          _ = :sys.get_state(context.attachment.media_ingress)
          _ = :sys.get_state(stt)
          _ = :sys.get_state(Session.provider(:sys.get_state(stt).session))
          _ = :sys.get_state(stt)
          old_turn_ref = await_stt_turn_ref(stt)
          assert is_reference(old_turn_ref)

          if unquote(delayed?) do
            {:messages, messages} = Process.info(context.authority, :messages)

            assert Enum.any?(messages, fn
                     {:vxpipe_stt_signal, ^stt, _, %Signal{kind: :turn_started}} -> true
                     _ -> false
                   end)
          else
            assert_receive {:vxpipe_event, %ParticipantTurnStarted{}}, 1_000

            assert is_map(
                     :sys.get_state(context.authority).speech_to_speech_capability.activity_turn
                   )
          end

          privacy = Map.fetch!(state.participant_transfer_runtime.plan.participants, "privacy")

          assert {:ok, policy} =
                   MediaPolicyAuthority.admit(
                     state.media_policy_authority,
                     privacy.participant_id
                   )

          refute policy.effective.record_audio
          assert MapSet.member?(policy.present_participant_ids, context.agent)
          assert MapSet.member?(policy.present_participant_ids, context.caller)

          fresh = await_new_stt_origin(stt, before.allocation_generation)
          assert is_map(fresh)
          old_turn_ref
        after
          if unquote(delayed?), do: :sys.resume(context.authority)
        end

      _ = :sys.get_state(context.authority)
      if unquote(delayed?), do: refute_received({:vxpipe_event, %ParticipantTurnStarted{}})

      rebound = recovered_sts_context(context, monitor)

      send(context.authority, {:vxpipe_sts_activity_origin_changed, context.capability, 999})

      assert :sys.get_state(context.authority).speech_to_speech_capability.pid ==
               rebound.capability

      push_sts(rebound)
      push_selected_stt(%{context | pcm: binary_part(context.pcm, 0, 6_400)})

      caller = context.caller

      assert_receive {:vxpipe_event, %ParticipantTurnStarted{participant_id: ^caller} = started},
                     1_000

      fresh_turn = :sys.get_state(context.authority).speech_to_speech_capability.activity_turn

      assert is_map(fresh_turn)

      old_end = %Signal{
        kind: :turn_ended,
        provider_sequence: 99,
        allocation_generation: before.allocation_generation,
        turn_ref: old_turn_ref,
        audio_input_interval: before.audio_input_interval,
        audio_output_interval: before.audio_output_interval,
        policy_revision: 0,
        provider_turn_index: 0,
        text: "NO"
      }

      send(context.authority, {:vxpipe_stt_signal, stt, identity, old_end})

      assert :sys.get_state(context.authority).speech_to_speech_capability.activity_turn ==
               fresh_turn

      refute_received {:vxpipe_event, %ParticipantTurnCompleted{}}

      push_selected_stt(
        %{context | pcm: binary_part(context.pcm, 6_400, byte_size(context.pcm) - 6_400)},
        1
      )

      assert_caller_text(context, started)
      output = collect_output(rebound.sink, [])
      settle_and_assert_reply(rebound, output)
    end
  end

  for mode <- ["external", "hybrid"] do
    test "#{mode} ignores a queued old STT onset after activity demand disappears" do
      clock = manual_stt_clock()

      context =
        room(true, %{}, :morse, unquote(mode), :deny_audio)
        |> Map.put(:stt_clock, clock)

      state = :sys.get_state(context.authority)
      connection = Map.fetch!(state.connections, context.command.connection_id)
      stt = connection.speech_to_text.capability
      monitor = Process.monitor(context.authority)
      assert :ok = :sys.suspend(context.authority)

      try do
        push_selected_stt(%{context | pcm: binary_part(context.pcm, 0, 6_400)})
        _ = :sys.get_state(context.attachment.media_ingress)
        _ = :sys.get_state(stt)
        _ = :sys.get_state(Session.provider(:sys.get_state(stt).session))
        _ = :sys.get_state(stt)

        # Provider work crosses the speech session/channel before STT forwards
        # the onset. Its turn reference acknowledges that complete delivery path.
        assert is_reference(await_stt_turn_ref(stt))
        {:messages, messages} = Process.info(context.authority, :messages)

        assert Enum.any?(messages, fn
                 {:vxpipe_stt_signal, ^stt, _, %Signal{kind: :turn_started}} -> true
                 _ -> false
               end)

        privacy = Map.fetch!(state.participant_transfer_runtime.plan.participants, "privacy")

        assert {:ok, _policy} =
                 MediaPolicyAuthority.admit(state.media_policy_authority, privacy.participant_id)

        assert {:ok, %{activity_origin: nil}} = SpeechToText.input_binding(stt)
      after
        :sys.resume(context.authority)
      end

      assert %{speech_to_speech_capability: nil} = closed = :sys.get_state(context.authority)
      assert SpeechToSpeech.recover(closed) == closed
      refute_received {:DOWN, ^monitor, :process, _, _reason}
      refute_received {:vxpipe_event, %ParticipantTurnStarted{}}
    end
  end

  for mode <- ["external", "hybrid"] do
    test "#{mode} retires an active controller when activity demand disappears" do
      context = room(true, %{}, :morse, unquote(mode), :deny_audio)
      state = :sys.get_state(context.authority)
      connection = Map.fetch!(state.connections, context.command.connection_id)
      stt = connection.speech_to_text.capability

      assert {:ok, %{activity_origin: origin, identity: identity}} =
               SpeechToText.input_binding(stt)

      assert {:ok, old_pcm} = Encoder.encode(context.config, "NO")
      caller = context.caller

      push_selected_stt(%{context | pcm: binary_part(context.pcm, 0, 6_400)})
      push_sts(%{context | pcm: old_pcm})
      assert_receive {:vxpipe_event, %ParticipantTurnStarted{participant_id: ^caller}}, 1_000

      active = :sys.get_state(context.authority)
      assert %{activity_turn: turn} = active.speech_to_speech_capability

      caller_turn =
        Map.fetch!(active.connections, context.command.connection_id).speech_to_text.turn

      assert is_reference(turn.turn_ref)
      assert turn.turn_ref == caller_turn.turn_ref
      assert turn.generation == origin.allocation_generation
      assert turn.source == context.command.connection_id

      monitor = Process.monitor(context.capability)
      privacy = Map.fetch!(state.participant_transfer_runtime.plan.participants, "privacy")

      assert {:ok, _policy} =
               MediaPolicyAuthority.admit(state.media_policy_authority, privacy.participant_id)

      assert_receive {:DOWN, ^monitor, :process, _, _}, 5_000
      assert %{speech_to_speech_capability: nil} = :sys.get_state(context.authority)
      assert {:ok, %{activity_origin: nil}} = SpeechToText.input_binding(stt)

      old_end = %Signal{
        kind: :turn_ended,
        provider_sequence: 99,
        allocation_generation: origin.allocation_generation,
        turn_ref: turn.turn_ref,
        audio_input_interval: origin.audio_input_interval,
        audio_output_interval: origin.audio_output_interval,
        policy_revision: caller_turn.policy_revision,
        provider_turn_index: caller_turn.provider_turn_index,
        text: "NO"
      }

      send(context.authority, {:vxpipe_stt_signal, stt, identity, old_end})
      assert %{speech_to_speech_capability: nil} = :sys.get_state(context.authority)
      _ = :sys.get_state(context.sink)
      _ = :sys.get_state(context.authority)
      sink = context.sink
      refute_received {:test_audio_output, ^sink, _}
      refute_received {:test_audio_output_finish, ^sink, _}
      refute_received {:vxpipe_event, %AgentSpeechStarted{}}
      refute_received {:vxpipe_event, %AgentTurnCompleted{}}
    end
  end

  for mode <- ["external", "hybrid"] do
    test "#{mode} replaces an active pair after transcript-only STT rotation" do
      context = room(true, %{}, :morse, unquote(mode), :no_transcripts)
      monitor = Process.monitor(context.capability)
      assert {:ok, old_pcm} = Encoder.encode(context.config, "NO")
      state = :sys.get_state(context.authority)
      connection = Map.fetch!(state.connections, context.command.connection_id)
      stt = connection.speech_to_text.capability
      assert {:ok, %{activity_origin: before}} = SpeechToText.input_binding(stt)

      push_selected_stt(%{context | pcm: binary_part(context.pcm, 0, 6_400)})
      push_sts(%{context | pcm: old_pcm})
      assert_receive {:vxpipe_event, %ParticipantTurnStarted{}}, 1_000
      assert is_map(:sys.get_state(context.authority).speech_to_speech_capability.activity_turn)

      privacy = Map.fetch!(state.participant_transfer_runtime.plan.participants, "privacy")

      assert {:ok, policy} =
               MediaPolicyAuthority.admit(state.media_policy_authority, privacy.participant_id)

      refute policy.effective.save_transcripts

      fresh = await_new_stt_origin(stt, before.allocation_generation)
      assert is_map(fresh)
      assert fresh.audio_input_interval == before.audio_input_interval
      assert fresh.audio_output_interval == before.audio_output_interval

      rebound = recovered_sts_context(context, monitor)
      push_sts(rebound)
      push_selected_stt(context)
      assert_caller_text(context)
      output = collect_output(rebound.sink, [])
      settle_and_assert_reply(rebound, output)
    end
  end

  for mode <- ["external", "hybrid"] do
    test "#{mode} replaces an active pair after selected agent presence loss and regrant" do
      context = room(true, %{}, :morse, unquote(mode))
      assert {:ok, old_pcm} = Encoder.encode(context.config, "NO")
      state = :sys.get_state(context.authority)
      connection = Map.fetch!(state.connections, context.command.connection_id)
      stt = connection.speech_to_text.capability
      policy_before = MediaPolicyAuthority.snapshot(state.media_policy_authority)
      assert {:ok, %{activity_origin: before}} = SpeechToText.input_binding(stt)

      push_selected_stt(%{context | pcm: binary_part(context.pcm, 0, 6_400)})
      push_sts(%{context | pcm: old_pcm})
      assert_receive {:vxpipe_event, %ParticipantTurnStarted{}}, 1_000
      assert is_map(:sys.get_state(context.authority).speech_to_speech_capability.activity_turn)

      assert {:ok, absent} =
               MediaPolicyAuthority.leave(state.media_policy_authority, context.agent)

      refute MapSet.member?(absent.present_participant_ids, context.agent)

      assert {:ok, restored} =
               MediaPolicyAuthority.admit(state.media_policy_authority, context.agent)

      assert MapSet.member?(restored.present_participant_ids, context.agent)

      assert Snapshot.interval(restored, :audio_input, context.caller) ==
               before.audio_input_interval

      assert Snapshot.interval(restored, :audio_output, context.caller) ==
               before.audio_output_interval

      assert Snapshot.interval(restored, :speech_to_text, context.caller) ==
               Snapshot.interval(policy_before, :speech_to_text, context.caller)

      fresh = await_new_stt_origin(stt, before.allocation_generation)
      assert is_map(fresh)

      rebound =
        Enum.reduce_while(1..200, nil, fn _, _ ->
          case :sys.get_state(context.authority).speech_to_speech_capability do
            %{pid: capability, ingress: ingress, input_epoch: epoch}
            when capability != context.capability and is_pid(ingress) and is_reference(epoch) ->
              {:halt, %{context | capability: capability, ingress: ingress}}

            _pending ->
              {:cont, nil}
          end
        end)

      assert is_map(rebound)
      push_sts(rebound)
      push_selected_stt(context)
      assert_caller_text(context)
      output = collect_output(rebound.sink, [])
      settle_and_assert_reply(rebound, output)
    end
  end

  for mode <- ["external", "hybrid"] do
    test "#{mode} keeps permitted human transcription after STS audio is denied" do
      clock = manual_stt_clock()

      context =
        room(true, %{}, :morse, unquote(mode), :deny_audio)
        |> Map.put(:stt_clock, clock)

      state = :sys.get_state(context.authority)
      connection = Map.fetch!(state.connections, context.command.connection_id)
      stt = connection.speech_to_text.capability
      assert {:ok, %{audio_origin: before}} = SpeechToText.input_binding(stt)
      privacy = Map.fetch!(state.participant_transfer_runtime.plan.participants, "privacy")

      assert {:ok, policy} =
               MediaPolicyAuthority.admit(state.media_policy_authority, privacy.participant_id)

      assert policy.effective.transcript_routes == :unrestricted

      assert %{allocation_generation: generation} =
               await_new_stt_origin(stt, before.allocation_generation, :audio_origin)

      assert generation != before.allocation_generation
      assert {:ok, %{activity_origin: nil}} = SpeechToText.input_binding(stt)
      assert %{speech_to_speech_capability: nil} = :sys.get_state(context.authority)

      push_selected_stt(context)
      caller = context.caller

      assert_receive {:vxpipe_event,
                      %ParticipantTranscription{participant_id: ^caller, text: "HI", final: true}},
                     1_000

      refute_received {:test_audio_output_finish, _, _}
      refute_received {:vxpipe_event, %AgentTurnCompleted{}}
    end
  end

  test "reopening already-open room input preserves its caller publication epoch" do
    context = room(false)
    state = :sys.get_state(context.authority)
    epoch = state.speech_to_speech_capability.input_epoch
    assert is_reference(epoch)
    assert Vxpipe.CallEngine.RoomAuthority.SpeechToSpeech.release(state) == state
    assert :sys.get_state(context.capability).input_epoch == epoch
  end

  test "provider duplex without call STT completes an end-to-end turn" do
    context = room(false, %{}, :duplex, "provider")
    assert context.attachment.media_ingress == nil
    assert :sys.get_state(context.capability).caller_source == :sts

    push_sts(context)
    assert_caller_text(context)
    output = collect_output(context.sink, [])
    settle_and_assert_reply(context, output)
  end

  for mode <- ["external", "hybrid"] do
    test "#{mode} turn control completes a turn using standalone caller STT" do
      context = room(true, %{}, :morse, unquote(mode))
      assert is_pid(context.attachment.media_ingress)
      assert :sys.get_state(context.capability).caller_source == :human_stt

      push_sts(context)
      push_selected_stt(context)
      assert_caller_text(context)
      settle_and_assert_reply(context, collect_output(context.sink, []))
    end
  end

  test "provider with call STT selects standalone STT when demand exists" do
    context = room(true)
    state = :sys.get_state(context.authority)

    assert Map.get(state.speech_to_text_runtime, context.caller) != nil
    assert context.attachment.media_ingress != nil
    assert :sys.get_state(context.capability).caller_source == :human_stt

    connection = Map.fetch!(state.connections, context.command.connection_id)

    assert {:ok, %{allocation_generation: generation}} =
             SpeechToText.input_binding(connection.speech_to_text.capability)

    assert generation != nil

    push_sts(context)
    push_selected_stt(context)
    assert_caller_text(context)
    output = collect_output(context.sink, [])
    settle_and_assert_reply(context, output)
  end

  test "provider without call STT uses native caller evidence" do
    context = room(false)
    state = :sys.get_state(context.authority)

    assert Map.get(state.speech_to_text_runtime, context.caller) == nil
    assert context.attachment.media_ingress == nil
    assert :sys.get_state(context.capability).caller_source == :sts

    push_sts(context)
    assert_caller_text(context)
    output = collect_output(context.sink, [])
    settle_and_assert_reply(context, output)
  end

  test "provider with call STT and no demand stays ready with selected source and no provider session" do
    context =
      room(true, %{}, :morse, "provider", false, false,
        media_policy: %{transcript_routes: %{}, save_transcripts: false}
      )

    state = :sys.get_state(context.authority)

    assert Map.get(state.speech_to_text_runtime, context.caller) != nil
    assert :sys.get_state(context.capability).caller_source == :human_stt
    assert is_pid(context.attachment.media_ingress)

    connection = Map.fetch!(state.connections, context.command.connection_id)

    assert {:ok, %{allocation_generation: nil, audio_origin: nil, activity_origin: nil}} =
             SpeechToText.input_binding(connection.speech_to_text.capability)
  end

  test "caller speech reaches allowed listeners and the agent while stored transcripts omit its text" do
    archive = [
      enabled: true,
      writer: {CallEngine.TestCollectingArchiveWriter, self()},
      maximum_pending_facts: 64,
      retry_delay_ms: 5,
      drain_timeout_ms: 1_000
    ]

    context =
      room(true, %{}, :morse, "provider", :no_transcripts, false,
        archive: archive,
        media_policy: %{
          save_transcripts: false,
          transcript_routes: %{"caller" => ["assistant", "caller"], "assistant" => ["caller"]}
        }
      )

    plan = :sys.get_state(context.authority).participant_transfer_runtime.plan
    monitor_id = plan.participants["privacy"].participant_id

    {:ok, join} =
      CallEngine.Command.JoinParticipant.new(
        tenant_id: plan.tenant_id,
        actor_id: plan.actor_id,
        room_id: plan.room_id,
        participant_id: monitor_id,
        role: :monitor,
        deadline: DateTime.add(DateTime.utc_now(), 5, :second)
      )

    assert {:ok, _} = CallEngine.join_participant(join)

    monitor_command = %{context.command | participant_id: monitor_id, connection_id: "observer"}

    observer =
      Task.async(fn ->
        receive do
          {:vxpipe_event, %ParticipantTranscription{}} -> :received_transcript
          :finish -> :no_transcript
        end
      end)

    connection =
      start_supervised!(
        {TestTransferConnection, [command: monitor_command, output: nil, observer: observer.pid]},
        id: :monitor_connection
      )

    assert {:ok, _} = GenServer.call(connection, :attach)

    push_sts(context)
    push_selected_stt(context)
    assert_caller_text(context)
    settle_and_assert_reply(context, collect_output(context.sink, []))

    caller_id = context.caller

    assert_receive {:test_archive_fact,
                    %{
                      kind: :participant_transcription_final,
                      participant_id: ^caller_id,
                      source_policy: %{"save_transcripts" => false},
                      payload: payload
                    }},
                   1_000

    refute Map.has_key?(payload, "text")
    _ = TestTransferConnection.run(monitor_command, fn -> :ok end)
    send(observer.pid, :finish)
    assert Task.await(observer) == :no_transcript
  end

  test "Google final arriving after reply playback retains room-owned caller identity" do
    context = room(false, %{}, :google)
    push_sts(%{context | pcm: :binary.copy(<<0, 0>>, 320)})
    caller = context.caller
    agent = context.agent
    google_deliver(context, %{"voiceActivity" => %{"type" => "ACTIVITY_START"}})

    assert_receive {:vxpipe_event, %ParticipantTurnStarted{participant_id: ^caller} = started},
                   1_000

    google_deliver(context, %{"voiceActivity" => %{"type" => "ACTIVITY_END"}})

    assert_receive {:vxpipe_event, %ParticipantTurnCompleted{participant_id: ^caller} = ended},
                   1_000

    refute_received {:vxpipe_event, %ParticipantTranscription{final: true}}

    pcm = :binary.copy(<<1, 0>>, 480)

    google_deliver(context, %{
      "serverContent" => %{
        "outputTranscription" => %{"text" => "REPLY"},
        "modelTurn" => %{
          "parts" => [
            %{
              "inlineData" => %{
                "mimeType" => "audio/pcm;rate=24000",
                "data" => Base.encode64(pcm)
              }
            }
          ]
        },
        "generationComplete" => true
      }
    })

    assert collect_output(context.sink, []) == :binary.copy(<<1, 0>>, 320)
    assert :ok = TestAudioOutputSink.playback_progress(context.sink, 20, 20)
    assert :ok = TestAudioOutputSink.playback_completed(context.sink)
    assert_receive {:vxpipe_event, %TextOutput{participant_id: ^agent, text: "REPLY"}}, 1_000
    assert_receive {:vxpipe_event, %AgentTurnCompleted{participant_id: ^agent}}, 1_000
    _ = :sys.get_state(context.provider)

    google_deliver(context, %{"serverContent" => %{"inputTranscription" => %{"text" => "CALLER"}}})

    assert_receive {:vxpipe_event,
                    %ParticipantTranscription{
                      participant_id: ^caller,
                      text: "CALLER",
                      final: true
                    } = text},
                   1_000

    assert String.starts_with?(text.correlation_id, "turn_")
    assert String.starts_with?(text.command_id, "cmd_")
    assert text.correlation_id == started.correlation_id
    assert ended.correlation_id == started.correlation_id
    assert text.command_id == started.command_id
    assert ended.command_id == started.command_id
    assert text.connection_id == context.command.connection_id
    assert ended.sequence < text.sequence
    assert :sys.get_state(context.authority).sts_caller_turns == %{}
    assert :sys.get_state(context.capability).caller_turns == %{}
    refute_received {:vxpipe_event, %ParticipantTurnStarted{}}
    refute_received {:vxpipe_event, %ParticipantTurnCompleted{}}
    refute_received {:vxpipe_event, %ParticipantTranscription{final: true}}
  end

  test "a live Morse STS room tool uses public IDs throughout execution and settlement" do
    context = room(false, %{"echo_context" => %{type: "host", tool: "echo_context"}})

    assert :ok =
             CallEngine.Capability.SpeechToSpeech.push_text(
               context.capability,
               "TOOL echo_context {}"
             )

    assert_receive {:vxpipe_event, %ToolCallStarted{} = started}, 1_000
    assert_receive {:vxpipe_event, %ToolCallCompleted{} = completed}, 1_000
    assert String.starts_with?(started.tool_call_id, "tlatt_")
    assert String.starts_with?(started.command_id, "cmd_")
    assert String.starts_with?(started.correlation_id, "turn_")
    assert completed.tool_call_id == started.tool_call_id
    assert completed.command_id == started.command_id
    assert completed.correlation_id == started.correlation_id

    assert completed.result == %{
             "tool_call_id" => started.tool_call_id,
             "command_id" => started.command_id,
             "correlation_id" => started.correlation_id,
             "connection_id" => context.command.connection_id,
             "agent_id" => context.agent
           }

    assert :sys.get_state(context.authority).sts_tool_calls == %{}
    assert :sys.get_state(context.capability).tool_calls == %{}
    refute_received {:vxpipe_event, %AgentSpeechStarted{}}
    refute_received {:vxpipe_event, %ToolCallStarted{}}
    refute_received {:vxpipe_event, %ToolCallCompleted{}}
  end

  defp room(
         human_stt?,
         tools \\ %{},
         provider \\ :morse,
         turn_control \\ "provider",
         recording_toggle? \\ false,
         source_control? \\ false,
         options \\ []
       ) do
    {media_policy, options} = Keyword.pop(options, :media_policy, %{})
    {morse, options} = Keyword.pop(options, :morse, @morse)

    plan =
      compile_plan(
        human_stt?,
        tools,
        turn_control,
        recording_toggle?,
        provider,
        media_policy,
        morse
      )

    caller = Map.fetch!(plan.participants, plan.entry_caller)
    agent = Map.fetch!(plan.participants, plan.entry_receiver)
    sink = start_supervised!({TestAudioOutputSink, observer: self()})

    options =
      if provider == :google do
        bindings = %{
          {plan.tenant_id, "google", "default"} => %{"api_key" => "synthetic-room-key"}
        }

        Keyword.put(
          options,
          :credential_source,
          {CallEngine.TestTenantCredentialSource, {:await, self(), bindings}}
        )
      else
        options
      end

    assert {:ok, room} = TestCallStartup.start_call(plan, options)
    [{authority, _}] = Registry.lookup(CallEngine.RoomRegistry, {plan.tenant_id, plan.room_id})

    assert {:ok, command} =
             AttachConnection.new(
               tenant_id: plan.tenant_id,
               actor_id: plan.actor_id,
               room_id: plan.room_id,
               incarnation_id: room.incarnation_id,
               participant_id: caller.participant_id,
               connection_id: "source-#{System.unique_integer([:positive])}",
               deadline: DateTime.add(DateTime.utc_now(), 5, :second)
             )

    assert {:ok, _attachment} =
             TestTransferConnection.attach(command, sink,
               input_track: @track,
               source_control?: source_control?
             )

    install_google_fixture(authority, provider)
    wire = google_ready(provider)
    TestCallStartup.await_ready(plan.room_id)
    TestCallStartup.discard_setup_audio(sink)
    attachment = TestTransferConnection.attachment(command)

    assert {:ok, %{ingress: ingress}} =
             CallEngine.speech_to_speech_input_configuration(attachment)

    capability =
      ParticipantCapabilitySupervisor.whereis_speech_to_speech(
        plan.tenant_id,
        plan.room_id,
        agent.participant_id
      )

    assert {:ok, config} = Config.new(morse)
    assert {:ok, pcm} = Encoder.encode(config, "HI")

    %{
      data:
        if(Map.has_key?(tools, "data_request"),
          do: Voice.context(plan, room, caller, command.connection_id)
        ),
      attachment: attachment,
      command: command,
      sink: sink,
      config: config,
      pcm: pcm,
      capability: capability,
      wire: wire,
      provider: Session.provider(:sys.get_state(capability).session),
      ingress: ingress,
      authority: authority,
      caller: caller.participant_id,
      agent: agent.participant_id
    }
  end

  defp install_google_fixture(_authority, provider) when provider in [:morse, :duplex], do: :ok

  defp install_google_fixture(authority, :google) do
    TestCallStartup.install_sts_fixture(authority,
      wire_module: TestGoogleSTSTransport,
      wire_options: [observer: self()]
    )
  end

  defp google_ready(provider) when provider in [:morse, :duplex], do: nil

  defp google_ready(:google) do
    assert_receive {:test_google_sts_started, wire, _}, 1_000
    assert_receive {:test_google_sts_control, ^wire, _}, 1_000
    TestGoogleSTSTransport.deliver(wire, JSON.encode!(%{"setupComplete" => %{}}))
    wire
  end

  defp google_deliver(context, message) do
    TestGoogleSTSTransport.deliver(context.wire, JSON.encode!(message))
    _ = :sys.get_state(context.wire)
    _ = :sys.get_state(context.provider)
    _ = :sys.get_state(context.capability)
    _ = :sys.get_state(context.authority)
  end

  defp push_human_stt(context) do
    assert is_pid(context.attachment.media_ingress)

    assert :ok =
             TestTransferConnection.run(context.command, fn ->
               CallEngine.push_audio(context.attachment, stt_frame(context, context.pcm, 0))
             end)
  end

  # The first H plus its letter gap supplies text while keeping the HI turn
  # open. A native tone onset alone is no longer default human-start authority.
  defp await_stt_turn_ref(stt) do
    result =
      Enum.reduce_while(1..200, nil, fn _, _ ->
        case Map.keys(:sys.get_state(stt).turn_indexes) do
          [reference] -> {:halt, reference}
          [] -> {:cont, nil}
        end
      end)

    assert is_reference(result)
    result
  end

  defp push_selected_stt(context, sequence \\ 0) do
    result =
      Enum.reduce_while(1..100, nil, fn _, _ ->
        result =
          TestTransferConnection.run(context.command, fn ->
            CallEngine.push_audio(context.attachment, stt_frame(context, context.pcm, sequence))
          end)

        if result == {:error, :stale_frame}, do: {:cont, result}, else: {:halt, result}
      end)

    assert result == :ok
  end

  defp stt_frame(context, pcm, sequence) do
    frame = frame(context, pcm, sequence, Map.get(context, :source_epoch))

    case Map.get(context, :stt_clock) do
      nil -> frame
      clock -> %{frame | received_at: :atomics.add_get(clock, 1, 1)}
    end
  end

  defp manual_stt_clock do
    clock = :atomics.new(1, [])
    :atomics.put(clock, 1, System.monotonic_time(:millisecond))
    clock_function = fn -> :atomics.get(clock, 1) end
    settings = Application.fetch_env!(:vxpipe_call_engine, CallEngine.Application)
    speech = Keyword.fetch!(settings, :speech_to_text)

    providers =
      Map.update!(Keyword.fetch!(speech, :providers), STTSession, fn options ->
        Keyword.update!(options, :media_ingress, fn ingress ->
          Keyword.put(ingress, :clock, clock_function)
        end)
      end)

    settings = Keyword.put(settings, :speech_to_text, Keyword.put(speech, :providers, providers))
    Application.put_env(:vxpipe_call_engine, CallEngine.Application, settings)
    clock
  end

  defp push_sts(context, sequence_offset \\ 0) do
    for {chunk, sequence} <-
          Enum.with_index(
            for(<<chunk::binary-size(320) <- context.pcm>>, do: chunk),
            sequence_offset
          ) do
      assert :ok =
               TestTransferConnection.run(context.command, fn ->
                 CallEngine.push_speech_to_speech_audio(
                   context.attachment,
                   frame(context, chunk, sequence)
                 )
               end)

      settled =
        Enum.reduce_while(1..100, nil, fn _, _ ->
          _ = :sys.get_state(context.capability)
          stats = STSIngress.stats(context.ingress)

          if stats.queued == 0 and not stats.in_flight?,
            do: {:halt, stats},
            else: {:cont, stats}
        end)

      assert %{queued: 0, in_flight?: false, dropped: 0} = settled
    end
  end

  defp frame(context, pcm, sequence, source_epoch \\ nil) do
    identity =
      Map.take(context.command, [
        :tenant_id,
        :room_id,
        :incarnation_id,
        :participant_id,
        :connection_id
      ])

    struct!(
      AudioFrame,
      Map.merge(
        identity,
        Map.merge(@track, %{
          payload: pcm,
          sequence_number: sequence,
          timestamp: sequence * 160,
          source_epoch: source_epoch,
          received_at: System.monotonic_time(:millisecond)
        })
      )
    )
  end

  defp assert_caller_text(context, started \\ nil) do
    caller = context.caller

    assert_receive {:vxpipe_event,
                    %ParticipantTranscription{participant_id: ^caller, text: "HI", final: true} =
                      text},
                   1_000

    started =
      if started do
        started
      else
        assert_receive {:vxpipe_event, %ParticipantTurnStarted{participant_id: ^caller} = event},
                       1_000

        event
      end

    assert_receive {:vxpipe_event,
                    %ParticipantTurnCompleted{participant_id: ^caller} = completed},
                   1_000

    assert String.starts_with?(started.correlation_id, "turn_")
    assert String.starts_with?(started.command_id, "cmd_")
    assert text.correlation_id == started.correlation_id
    assert completed.correlation_id == started.correlation_id
    assert text.command_id == started.command_id
    assert completed.command_id == started.command_id
    assert started.connection_id == context.command.connection_id
    assert started.sequence < text.sequence
    assert text.sequence < completed.sequence
    assert started.modality == :audio
    assert completed.modality == :audio
  end

  defp collect_output(sink, frames) do
    receive do
      {:test_audio_output, ^sink, frame} ->
        assert frame.sample_rate == 16_000
        collect_output(sink, [frame.payload | frames])

      {:test_audio_output_finish, ^sink, _turn} ->
        frames |> Enum.reverse() |> IO.iodata_to_binary()
    after
      2_000 -> flunk("STS reply did not reach the room sink")
    end
  end

  defp settle_and_assert_reply(context, output) do
    assert {:ok, decoder} = Decoder.new(%{context.config | sample_rate: 16_000})
    assert {:ok, _decoder, events} = Decoder.push(decoder, output)
    assert {:final, "RECEIVED HI"} in events
    assert_receive {:vxpipe_event, %AgentSpeechStarted{} = started}, 1_000
    assert String.starts_with?(started.correlation_id, "turn_")
    assert String.starts_with?(started.command_id, "cmd_")
    assert started.connection_id == context.command.connection_id
    refute_received {:vxpipe_event, %TextOutput{}}
    played = div(byte_size(output) * 1_000, 16_000 * 2)
    assert :ok = TestAudioOutputSink.playback_progress(context.sink, played, played)
    assert :ok = TestAudioOutputSink.playback_completed(context.sink)
    agent = context.agent

    assert_receive {:vxpipe_event,
                    %TextOutput{
                      participant_id: ^agent,
                      source_participant_id: ^agent,
                      text: "RECEIVED HI",
                      will_be_spoken: true
                    } = text},
                   1_000

    assert_receive {:vxpipe_event, %AgentTurnCompleted{participant_id: ^agent} = completed}, 1_000
    assert text.correlation_id == started.correlation_id
    assert completed.correlation_id == started.correlation_id
    assert text.command_id == started.command_id
    assert completed.command_id == started.command_id
    _ = :sys.get_state(context.capability)
    _ = :sys.get_state(context.authority)
    _ = TestTransferConnection.run(context.command, fn -> :ok end)
    refute_received {:vxpipe_event, %ParticipantTranscription{final: true}}
    refute_received {:vxpipe_event, %ParticipantTurnStarted{}}
    refute_received {:vxpipe_event, %ParticipantTurnCompleted{}}
    refute_received {:vxpipe_event, %TextOutput{}}
    refute_received {:vxpipe_event, %AgentTurnCompleted{}}
    refute_received {:vxpipe_event, %AgentTurnInterrupted{}}
  end

  defp compile_plan(
         human_stt?,
         tools,
         turn_control,
         recording_toggle?,
         provider,
         media_policy,
         morse
       ) do
    speech = %{provider: "morse", model: "morse", options: Map.new(morse)}

    agent = %{
      speech_to_speech: put_in(speech, [:options, :turn_control], turn_control)
    }

    agent =
      cond do
        provider == :google ->
          %{speech_to_speech: %{provider: "google", model: "gemini-3.8-live"}}

        provider == :duplex ->
          duplex_speech = %{provider: "morse", model: "morse-duplex", options: Map.new(morse)}

          %{speech_to_speech: duplex_speech}

        true ->
          agent
      end

    participants = %{
      "caller" => %{
        type: "human",
        connection: %{service: "web", mode: "receive", admission: "start_call"}
      },
      "assistant" => %{
        type: "agent",
        prompt: "Reply in Morse.",
        tools: tools,
        transfers: [],
        first_message: %{mode: "wait_for_input"},
        capabilities: agent
      }
    }

    privacy_settings = privacy_settings(recording_toggle?)

    participants =
      if privacy_settings != nil do
        Map.put(participants, "privacy", %{
          type: "human",
          connection: %{service: "web", mode: "receive", admission: "start_call"},
          capabilities: %{},
          while_present: privacy_settings
        })
      else
        participants
      end

    source = %{
      media_policy: Map.put(media_policy, :record_audio, recording_toggle? == true),
      schema_version: FlowDefinition.schema_version(),
      wait_sounds: nil,
      incoming_call: %{caller: "caller", handled_by: "assistant"},
      defaults: %{
        model_type: "speech_to_speech",
        capabilities: if(human_stt?, do: %{speech_to_text: speech}, else: %{})
      },
      participants: participants
    }

    source =
      if Map.has_key?(tools, "data_request") do
        source
        |> Map.put(:call_variables, %{sections: Voice.sections()})
        |> put_in([:participants, "assistant", :variable_permissions], %{"crm" => ["read"]})
      else
        source
      end

    assert {:ok, spec} = FlowDefinition.new(source, resource_id: "sts-modes", revision: 1)

    assert {:ok, invocation} =
             CallInvocation.new(
               %{flow: %{id: "sts-modes", revision: 1}, transport: %{type: "web"}},
               tenant_id: "tenant-sts-modes",
               actor_id: "actor-sts-modes"
             )

    assert {:ok, plan} =
             FlowDefinitionCompiler.compile(spec, invocation, %{
               host_tools: %{
                 "echo_context" => CallEngine.STSContextTool,
                 "lifecycle" => CallEngine.STSLifecycleTool
               }
             })

    if Map.has_key?(tools, "data_request"), do: Voice.pin(plan, spec), else: plan
  end

  defp privacy_settings(false), do: nil
  defp privacy_settings(true), do: %{record_audio: false}
  defp privacy_settings(:deny_audio), do: %{audio_routes: %{}}
  defp privacy_settings(:no_transcripts), do: %{save_transcripts: false}

  defp await_new_stt_origin(stt, old_generation, field \\ :activity_origin) do
    deadline = System.monotonic_time(:millisecond) + 5_000
    poll_stt_origin(stt, old_generation, field, deadline)
  end

  defp recovered_sts_context(context, monitor) do
    old = context.capability
    assert_receive {:DOWN, ^monitor, :process, ^old, _reason}, 1_000
    %{pid: capability} = :sys.get_state(context.authority).speech_to_speech_capability
    session = :sys.get_state(capability).session
    _ = :sys.get_state(session.scope.admissions)

    for initializer <- Task.Supervisor.children(SessionTree.commands(session)) do
      initialization = Process.monitor(initializer)
      assert_receive {:DOWN, ^initialization, :process, ^initializer, _reason}, 1_000
    end

    _ = :sys.get_state(Channel.address(session))
    _ = :sys.get_state(capability)

    assert %{pid: ^capability, ingress: ingress, input_epoch: epoch} =
             :sys.get_state(context.authority).speech_to_speech_capability

    assert is_pid(ingress) and is_reference(epoch)
    %{context | capability: capability, ingress: ingress}
  end

  defp poll_stt_origin(stt, old_generation, field, deadline) do
    case SpeechToText.input_binding(stt) do
      {:ok, binding} ->
        case Map.get(binding, field) do
          %{allocation_generation: generation} = origin when generation != old_generation ->
            origin

          _pending ->
            wait_stt_origin(stt, old_generation, field, deadline)
        end

      _pending ->
        wait_stt_origin(stt, old_generation, field, deadline)
    end
  end

  defp wait_stt_origin(stt, old_generation, field, deadline) do
    if System.monotonic_time(:millisecond) >= deadline do
      flunk("selected STT did not replace its native allocation within startup budget")
    else
      receive do
      after
        10 -> poll_stt_origin(stt, old_generation, field, deadline)
      end
    end
  end
end
