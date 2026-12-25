defmodule Vxpipe.Providers.Twilio.MediaSessionTest do
  use ExUnit.Case, async: false

  alias Vxpipe.CallEngine.{FlowDefinition, CallInvocation, FlowDefinitionCompiler}
  alias Vxpipe.CallEngine.Media.AudioOutputFrame
  alias Vxpipe.CallEngine.Telephony.{Event, MediaPacket, Submission}
  alias Vxpipe.Calls.{PreparedCall, TelephonyAdmissionClaim}
  alias Vxpipe.Gateway.CallAdmission
  alias Vxpipe.Gateway.Media.{AudioOutput, OutputArbiter, RoomAudioEgress}

  alias Vxpipe.Gateway.Telephony.{
    IncomingLegActivationResult,
    MediaBinding,
    MediaSupervisor
  }

  @account_sid "AC00000000000000000000000000000000"
  @call_sid "CA00000000000000000000000000000000"
  @stream_sid "MZ00000000000000000000000000000000"

  test "runs Twilio PCMU in both directions through the common media session" do
    plan = compile_plan()
    caller = Map.fetch!(plan.participants, plan.entry_caller)
    assistant = Map.fetch!(plan.participants, plan.entry_receiver)
    assert {:ok, room} = Vxpipe.CallEngine.TestCallStartup.start_call_raw(plan)

    leg =
      start_supervised!(
        {Task, fn -> receive do: (:stop -> :ok) end},
        id: :twilio_media_session_leg
      )

    binding = binding(plan, room.incarnation_id, caller.participant_id, leg)
    socket = socket(self(), binding)
    claim = claim(plan, room.incarnation_id, caller.participant_id)
    root = start_supervised!({MediaSupervisor, name: nil})

    assert :ok =
             CallAdmission.handle_live_event(
               [telephony_media_supervisor: root],
               claim,
               activation(binding),
               socket,
               media_started_event(binding)
             )

    Vxpipe.CallEngine.TestCallStartup.await_open(plan)
    assert {:ok, snapshot} = MediaSupervisor.snapshot(binding.client_state_leg_id)
    assert is_pid(snapshot.audio_output)
    assert is_pid(snapshot.room_audio_ingress)
    assert is_pid(snapshot.room_audio_egress)
    assert {:ok, private_output, :ready} = OutputArbiter.readiness(snapshot.audio_output)
    assert private_output.scope == {:participant, caller.participant_id}
    assert {:ok, _room_output, :ready} = RoomAudioEgress.readiness(snapshot.room_audio_egress)

    assert {:ok, [media_connection, input, transport]} =
             Vxpipe.Gateway.Telephony.MediaSession.readiness_resources(
               binding.client_state_leg_id,
               input?: true
             )

    assert transport.instance == socket
    assert input.kind == :media_input

    identity = %{
      tenant_id: plan.tenant_id,
      room_id: plan.room_id,
      incarnation_id: room.incarnation_id,
      participant_id: caller.participant_id,
      connection_id: binding.client_state_leg_id
    }

    policy =
      room.incarnation_id
      |> Vxpipe.CallEngine.MediaPolicy.Authority.whereis()
      |> Vxpipe.CallEngine.MediaPolicy.Authority.snapshot()

    assert {:ok, graph} =
             Vxpipe.CallEngine.Media.ConnectionReadiness.prepare(
               media_connection.instance,
               identity,
               policy,
               audio_input?: true,
               room_output?: true
             )

    assert MapSet.new(graph, & &1.kind) ==
             MapSet.new([
               :media_connection,
               :media_input,
               :phone_transport,
               :private_output,
               :audio_output,
               :room_audio_ingress,
               :audio_input,
               :room_audio_egress,
               :audio_subscription,
               :room_output_binding
             ])

    collector =
      start_supervised!(
        {Vxpipe.CallEngine.Readiness.Collector,
         owner: self(),
         incarnation_id: room.incarnation_id,
         attempt_id: "phone-media",
         resources: graph,
         deadline_ms: System.monotonic_time(:millisecond) + 5_000}
      )

    assert_receive {:vxpipe_readiness_changed, ^collector, %{status: :ready}}, 2_000

    assert {:ok, media_track} =
             Vxpipe.Gateway.Telephony.MediaSession.input_track(binding.client_state_leg_id)

    assert media_track == %{track_id: @stream_sid, codec: :pcmu, sample_rate: 8_000, channels: 1}

    assert {:ok, preparation} =
             Vxpipe.CallEngine.Media.ConnectionReadiness.prepare_graph(
               media_connection.instance,
               identity,
               policy,
               audio_input?: true,
               room_output?: true
             )

    assert preparation.resources == graph
    assert preparation.input_track == media_track
    assert preparation.identity == identity

    # Observe the synthetic turn after the Entry cue has finished on the socket.
    send(socket, {:test_observe_output, self()})
    assert_receive {:observing_output, ^socket}
    generation = :sys.get_state(snapshot.audio_output).generation

    assert :ok =
             AudioOutput.push(
               snapshot.audio_output,
               output_frame(binding, assistant.participant_id, generation)
             )

    assert :ok = AudioOutput.finish(snapshot.audio_output, "turn-phone", self())
    assert_receive {:test_twilio_socket_send, message}, 2_000

    assert %{
             "event" => "media",
             "streamSid" => @stream_sid,
             "media" => %{"payload" => payload}
           } = JSON.decode!(message)

    assert {:ok, pcmu} = Base.decode64(payload)
    assert byte_size(pcmu) == 160
    assert_receive {:vxpipe_audio_playback, _output, "turn-phone", :started}, 2_000
    assert_receive {:vxpipe_audio_playback, _output, "turn-phone", {:completed, 20}}, 2_000

    interruption_frame = %{
      output_frame(binding, assistant.participant_id, generation)
      | correlation_id: "turn-interrupted",
        payload: :binary.copy(<<1_000::little-signed-16>>, 3 * 320)
    }

    assert :ok = AudioOutput.push(snapshot.audio_output, interruption_frame)

    assert {:ok, played_ms} =
             AudioOutput.interrupt(snapshot.audio_output, "turn-interrupted", self())

    assert played_ms >= 0
    assert_receive {:test_twilio_socket_clear, clear_message}, 2_000

    assert JSON.decode!(clear_message) == %{
             "event" => "clear",
             "streamSid" => @stream_sid
           }

    assert :ok =
             CallAdmission.handle_live_event(
               [],
               claim,
               activation(binding),
               socket,
               media_event(binding)
             )

    assert {:error, :wrong_media_source} =
             CallAdmission.handle_live_event(
               [],
               claim,
               activation(binding),
               self(),
               media_event(binding)
             )

    assert {:ok, ^media_connection, :ready} =
             Vxpipe.Gateway.Telephony.MediaSession.readiness(binding.client_state_leg_id)

    assert {:ok, ^graph} =
             Vxpipe.CallEngine.Media.ConnectionReadiness.prepare(
               media_connection.instance,
               identity,
               policy,
               audio_input?: true,
               room_output?: true
             )

    send(socket, {:test_stream, "wrong-stream", self()})
    assert_receive :test_stream_changed

    assert {:ok, _resource, :failed} =
             Vxpipe.Gateway.Telephony.MediaSession.readiness(binding.client_state_leg_id)

    assert {:error, :unavailable} =
             Vxpipe.Gateway.Telephony.MediaSession.input_track(binding.client_state_leg_id)
  end

  defp compile_plan do
    flow_input = %{
      schema_version: FlowDefinition.schema_version(),
      wait_sounds: %{call_setup: nil},
      incoming_call: %{caller: "caller", handled_by: "assistant"},
      defaults: %{
        model_type: "llm",
        capabilities: %{
          speech_to_text: %{provider: "morse", model: "morse"},
          model_inference: %{provider: "fixture", model: "google:test-model"},
          text_to_speech: %{provider: "morse", model: "morse"}
        }
      },
      call_variables: %{sections: %{}},
      participants: %{
        "caller" => %{
          type: "human",
          connection: %{
            service: "primary-phone",
            mode: "receive",
            admission: "start_call",
            number: "+15550001000"
          }
        },
        "assistant" => %{
          type: "agent",
          prompt: "Help the caller.",
          first_message: %{mode: "wait_for_input"},
          tools: %{},
          transfers: []
        }
      },
      limits: %{max_duration_ms: 60_000}
    }

    assert {:ok, flow} =
             FlowDefinition.new(flow_input,
               resource_id: unique_id("flow"),
               revision: 1
             )

    assert {:ok, invocation} =
             CallInvocation.new(
               %{
                 flow: %{id: flow.resource_id, revision: 1},
                 initial_variables: %{},
                 transport: %{type: "telephony"}
               },
               tenant_id: unique_id("tenant"),
               actor_id: unique_id("actor"),
               call_id: unique_id("call"),
               room_id: unique_id("room")
             )

    registries = %{
      host_tools: %{}
    }

    assert {:ok, plan} = FlowDefinitionCompiler.compile(flow, invocation, registries)
    plan
  end

  defp claim(plan, incarnation_id, participant_id) do
    %TelephonyAdmissionClaim{
      call: %PreparedCall{
        id: plan.call_id,
        tenant_key: plan.tenant_id,
        flow_id: plan.flow_id,
        flow_revision: plan.flow_revision,
        schema_version: plan.schema_version,
        participant_routes: %{},
        entry_caller: plan.entry_caller,
        entry_receiver: plan.entry_receiver,
        initial_variables: %{},
        plan: plan,
        plan_digest: :crypto.hash(:sha256, :erlang.term_to_binary(plan)),
        state: :running,
        room_id: plan.room_id,
        created_at: DateTime.utc_now(),
        started_at: DateTime.utc_now(),
        ended_at: nil,
        incarnation_id: incarnation_id,
        terminal_reason: nil
      },
      participant_ref: plan.entry_caller,
      participant_id: participant_id,
      provider: :twilio,
      service: "primary-phone",
      service_id: "10000000-0000-4000-8000-000000000001",
      provider_event_id: "event-incoming-1",
      provider_connection_id: @account_sid,
      provider_call_control_id: @call_sid,
      provider_call_leg_id: @call_sid,
      provider_call_session_id: nil,
      accepted_at: DateTime.utc_now()
    }
  end

  defp binding(plan, incarnation_id, participant_id, leg) do
    %MediaBinding{
      provider: :twilio,
      service_id: "primary-phone",
      ingress_key: "ingress-primary",
      tenant_id: plan.tenant_id,
      call_id: plan.call_id,
      room_id: plan.room_id,
      incarnation_id: incarnation_id,
      participant_id: participant_id,
      provider_connection_id: @account_sid,
      provider_call_control_id: @call_sid,
      provider_call_leg_id: @call_sid,
      provider_call_session_id: nil,
      client_state_leg_id: unique_id("connection"),
      leg: leg
    }
  end

  defp activation(binding) do
    %IncomingLegActivationResult{
      binding: binding,
      media_url: "wss://voice.example.test/api/telephony/twilio/media/test",
      submission: %Submission{
        status: :accepted,
        provider_call_control_id: binding.provider_call_control_id,
        provider_call_leg_id: binding.provider_call_leg_id,
        provider_call_session_id: nil
      }
    }
  end

  defp output_frame(binding, speaking_participant_id, generation) do
    %AudioOutputFrame{
      output_generation: generation,
      tenant_id: binding.tenant_id,
      room_id: binding.room_id,
      incarnation_id: binding.incarnation_id,
      participant_id: speaking_participant_id,
      connection_id: binding.client_state_leg_id,
      command_id: "command-phone",
      correlation_id: "turn-phone",
      codec: :linear16,
      sample_rate: 16_000,
      channels: 1,
      byte_order: :little,
      payload: :binary.copy(<<1_000::little-signed-16>>, 320),
      reply_to: self()
    }
  end

  defp media_event(binding) do
    %Event{
      kind: :media,
      provider: :twilio,
      provider_event_id: "#{@stream_sid}:2",
      provider_connection_id: binding.provider_connection_id,
      provider_call_control_id: binding.provider_call_control_id,
      provider_call_leg_id: binding.provider_call_leg_id,
      provider_call_session_id: nil,
      stream_id: @stream_sid,
      sequence_number: 1,
      media: %MediaPacket{
        codec: :pcmu,
        sample_rate: 8_000,
        channels: 1,
        sequence_number: 1,
        timestamp: 0,
        payload: :binary.copy(<<0xFF>>, 160)
      }
    }
  end

  defp media_started_event(binding) do
    %Event{
      kind: :media_started,
      provider: :twilio,
      provider_connection_id: binding.provider_connection_id,
      provider_call_control_id: binding.provider_call_control_id,
      provider_call_leg_id: binding.provider_call_leg_id,
      provider_call_session_id: nil,
      stream_id: @stream_sid
    }
  end

  defp socket(observer, binding) do
    start_supervised!(
      {Task,
       fn ->
         state = %{
           binding: binding,
           stream_id: @stream_sid,
           readiness_resource: Vxpipe.Gateway.Telephony.TransportReadiness.new(binding)
         }

         socket_loop(observer, state)
       end}
    )
  end

  defp socket_loop(observer, state) do
    receive do
      {:test_observe_output, pid} ->
        send(pid, {:observing_output, self()})
        socket_loop(observer, Map.put(state, :observe_output?, true))

      {:vxpipe_playback_command, @stream_sid, action, receiver, request} ->
        alias Vxpipe.Gateway.Telephony.PlaybackMarks

        {:ok, frames, marks} =
          PlaybackMarks.command(%PlaybackMarks{}, :twilio, @stream_sid, action, receiver, request)

        Enum.each(frames, fn {:text, message} ->
          decoded = JSON.decode!(message)

          case decoded["event"] do
            "clear" ->
              if state[:observe_output?], do: send(observer, {:test_twilio_socket_clear, message})

            "mark" ->
              PlaybackMarks.acknowledge(marks, decoded["mark"]["name"])
          end
        end)

        socket_loop(observer, state)

      {:vxpipe_twilio_socket_send, message} ->
        if state[:observe_output?], do: send(observer, {:test_twilio_socket_send, message})

        if state[:observe_output?] && JSON.decode!(message)["event"] == "clear" do
          send(observer, {:test_twilio_socket_clear, message})
        end

        socket_loop(observer, state)

      {:vxpipe_phone_readiness, receiver, reference} ->
        Vxpipe.Gateway.Telephony.TransportReadiness.reply(state, receiver, reference)
        socket_loop(observer, state)

      {:test_stream, stream, sender} ->
        send(sender, :test_stream_changed)
        socket_loop(observer, %{state | stream_id: stream})

      :stop ->
        :ok
    end
  end

  defp unique_id(prefix), do: "#{prefix}-#{System.unique_integer([:positive, :monotonic])}"
end
