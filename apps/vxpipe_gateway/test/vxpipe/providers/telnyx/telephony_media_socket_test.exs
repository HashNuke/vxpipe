defmodule Vxpipe.Providers.Telnyx.TelephonyMediaSocketTest do
  use ExUnit.Case, async: false

  alias Vxpipe.CallEngine.Telephony.Event
  alias Vxpipe.Gateway.Telephony.{LegSupervisor, MediaBinding}
  alias Vxpipe.Providers.Telnyx.TelephonyMediaSocket
  alias Vxpipe.Gateway.TestTelephonyCallBackend

  setup do
    backend = start_supervised!({TestTelephonyCallBackend, observer: self()})
    identity = identity()
    event = incoming_event()

    assert {:ok, leg} =
             LegSupervisor.start(
               LegSupervisor,
               identity,
               event,
               TestTelephonyCallBackend.backend(backend),
               fn -> ~U[2026-09-11 10:40:01.000000Z] end
             )

    assert :ok = Vxpipe.Gateway.Telephony.Leg.await(leg, 1_000)
    on_exit(fn -> LegSupervisor.stop(identity.identity, "call-leg-1") end)

    original = media_binding(leg)

    {:ok, command} =
      Vxpipe.CallEngine.Command.CreateRoom.new(
        tenant_id: original.tenant_id,
        actor_id: "socket-test",
        deadline: DateTime.add(DateTime.utc_now(), 60, :second)
      )

    {:ok, room} = Vxpipe.CallEngine.create_room(command)

    on_exit(fn ->
      Vxpipe.CallEngine.end_call(room.tenant_id, room.room_id, room.incarnation_id)
    end)

    binding = %{original | room_id: room.room_id, incarnation_id: room.incarnation_id}
    assert {:ok, socket} = TelephonyMediaSocket.init(%{binding: binding})

    %{binding: binding, socket: socket}
  end

  test "rejects managed media with missing, sealed or mismatched cleanup ownership", context do
    binding = context.binding

    cleanup = %{
      tenant_key: binding.tenant_id,
      call_id: binding.call_id,
      room_id: binding.room_id,
      incarnation_id: binding.incarnation_id
    }

    managed = Map.put(binding, :cleanup_binding, cleanup)

    assert {:stop, :cleanup_unavailable, {1008, _}, _} =
             TelephonyMediaSocket.init(%{binding: managed, clock: fn -> 0 end})

    {:ok, tracker} = Vxpipe.Gateway.CallCleanupSupervisor.start_new(cleanup)

    on_exit(fn ->
      DynamicSupervisor.terminate_child(Vxpipe.Gateway.CallCleanupSupervisor, tracker)
    end)

    mismatched = %{managed | call_id: "different-call"}

    assert {:stop, :cleanup_unavailable, {1008, _}, _} =
             TelephonyMediaSocket.init(%{binding: mismatched, clock: fn -> 0 end})

    assert :ok = Vxpipe.Gateway.CallCleanup.seal(tracker)

    assert {:stop, :cleanup_unavailable, {1008, _}, _} =
             TelephonyMediaSocket.init(%{binding: managed, clock: fn -> 0 end})

    assert %{resources: resources} = Vxpipe.Gateway.CallCleanup.snapshot(tracker)
    assert resources == %{}
  end

  test "closes when its exact room ends while the carrier owner remains", context do
    binding = context.binding

    assert :ok =
             Vxpipe.CallEngine.end_call(
               binding.tenant_id,
               binding.room_id,
               binding.incarnation_id
             )

    assert_receive {:DOWN, monitor, :process, process, reason}, 1_000

    assert {:stop, :normal, {1000, "room ended"}, _socket} =
             TelephonyMediaSocket.handle_info(
               {:DOWN, monitor, :process, process, reason},
               context.socket
             )

    assert is_map(:sys.get_state(binding.leg))
  end

  test "rejects media startup for a stale room incarnation", context do
    invalid = %{context.binding | incarnation_id: "stale-room"}

    assert {:stop, :room_unavailable, {1008, "room unavailable"}, _state} =
             TelephonyMediaSocket.init(%{binding: invalid, clock: fn -> 0 end})
  end

  test "pins the start frame and dispatches only that stream to the exact leg", context do
    assert {:ok, socket} =
             TelephonyMediaSocket.handle_in(
               {JSON.encode!(start_message()), opcode: :text},
               context.socket
             )

    assert_receive {:test_live_telephony_event,
                    %Event{kind: :media_started, stream_id: "stream-1"}, source}

    assert source == self()

    assert {:ok, _socket} =
             TelephonyMediaSocket.handle_in(
               {JSON.encode!(media_message()), opcode: :text},
               socket
             )

    assert_receive {:test_live_telephony_event,
                    %Event{
                      kind: :media,
                      stream_id: "stream-1",
                      provider_call_leg_id: "call-leg-1"
                    }, ^source}
  end

  test "media carries socket admission evidence through the Leg dispatcher", context do
    assert {:ok, socket} =
             TelephonyMediaSocket.init(%{
               binding: context.binding,
               media_clock: fn -> 2_000 end
             })

    assert {:ok, socket} =
             TelephonyMediaSocket.handle_in(
               {JSON.encode!(start_message()), opcode: :text},
               socket
             )

    assert_receive {:test_live_telephony_event, %Event{kind: :media_started}, _source}

    assert {:ok, _socket} =
             TelephonyMediaSocket.handle_in(
               {JSON.encode!(media_message()), opcode: :text},
               socket
             )

    assert_receive {:test_live_telephony_event, %Event{kind: :media} = event, _source}
    assert Map.fetch!(event.media, :received_at) == 2_000
    assert Map.fetch!(event.media, :source_epoch) == socket.source_epoch
  end

  test "rotates its source epoch across hold and arm with marks live", context do
    assert {:ok, socket} =
             TelephonyMediaSocket.init(%{binding: context.binding, media_clock: fn -> 3_000 end})

    assert {:ok, socket} =
             TelephonyMediaSocket.handle_in(
               {JSON.encode!(start_message()), opcode: :text},
               socket
             )

    assert_receive {:test_live_telephony_event, %Event{kind: :media_started}, source}

    assert {:ok, socket} =
             TelephonyMediaSocket.handle_in(
               {JSON.encode!(media_message()), opcode: :text},
               socket
             )

    assert_receive {:test_live_telephony_event, %Event{kind: :media, media: old_media}, ^source}
    old_epoch = old_media.source_epoch
    assert is_reference(old_epoch)

    token = make_ref()
    deadline_ms = System.monotonic_time(:millisecond) + 5_000

    assert {:ok, socket} =
             TelephonyMediaSocket.handle_info(
               {:vxpipe_sts_source_hold,
                %{reply_to: self(), token: token, deadline_ms: deadline_ms}},
               socket
             )

    assert_receive {:vxpipe_sts_source_hold_ack, ^token, {:ok, receipt}}
    assert receipt.old_epoch == old_epoch
    held_epoch = receipt.held_epoch
    assert is_reference(held_epoch)
    assert held_epoch != old_epoch
    assert socket.source_epoch == held_epoch

    request = make_ref()

    assert {:push, [{:text, _mark}], socket} =
             TelephonyMediaSocket.handle_info(
               {:vxpipe_playback_command, "stream-1", :drain, self(), request},
               socket
             )

    assert {:ok, socket} =
             TelephonyMediaSocket.handle_in(
               {JSON.encode!(media_message(2, 160)), opcode: :text},
               socket
             )

    assert_receive {:test_live_telephony_event, %Event{kind: :media, media: held_media}, ^source}
    assert held_media.source_epoch == held_epoch

    active_epoch = make_ref()

    assert {:ok, socket} =
             TelephonyMediaSocket.handle_info(
               {:vxpipe_sts_source_arm,
                %{
                  reply_to: self(),
                  token: token,
                  active_epoch: active_epoch,
                  deadline_ms: deadline_ms
                }},
               socket
             )

    assert_receive {:vxpipe_sts_source_arm_ack, ^token, {:ok, ^active_epoch}}
    assert socket.source_epoch == active_epoch
  end

  test "a frame dispatched before hold keeps its old epoch across a stalled Leg", context do
    assert {:ok, socket} =
             TelephonyMediaSocket.init(%{binding: context.binding, media_clock: fn -> 3_000 end})

    assert {:ok, socket} =
             TelephonyMediaSocket.handle_in(
               {JSON.encode!(start_message()), opcode: :text},
               socket
             )

    assert_receive {:test_live_telephony_event, %Event{kind: :media_started}, source}

    :ok = :sys.suspend(context.binding.leg)

    on_exit(fn ->
      try do
        :sys.resume(context.binding.leg)
      catch
        :exit, _ -> :ok
      end
    end)

    # Stamped and queued in the stalled Leg before the cutover request.
    assert {:ok, socket} =
             TelephonyMediaSocket.handle_in(
               {JSON.encode!(media_message()), opcode: :text},
               socket
             )

    token = make_ref()
    deadline_ms = System.monotonic_time(:millisecond) + 5_000

    assert {:ok, socket} =
             TelephonyMediaSocket.handle_info(
               {:vxpipe_sts_source_hold,
                %{reply_to: self(), token: token, deadline_ms: deadline_ms}},
               socket
             )

    assert_receive {:vxpipe_sts_source_hold_ack, ^token, {:ok, receipt}}

    active_epoch = make_ref()

    assert {:ok, socket} =
             TelephonyMediaSocket.handle_info(
               {:vxpipe_sts_source_arm,
                %{
                  reply_to: self(),
                  token: token,
                  active_epoch: active_epoch,
                  deadline_ms: deadline_ms
                }},
               socket
             )

    assert_receive {:vxpipe_sts_source_arm_ack, ^token, {:ok, ^active_epoch}}

    :ok = :sys.resume(context.binding.leg)

    # The delayed Leg dispatch still carries the pre-hold epoch.
    assert_receive {:test_live_telephony_event, %Event{kind: :media, media: stale_media}, ^source}
    assert stale_media.source_epoch == receipt.old_epoch
    refute stale_media.source_epoch == active_epoch

    assert {:ok, _socket} =
             TelephonyMediaSocket.handle_in(
               {JSON.encode!(media_message(2, 160)), opcode: :text},
               socket
             )

    assert_receive {:test_live_telephony_event, %Event{kind: :media, media: fresh_media}, ^source}
    assert fresh_media.source_epoch == active_epoch
  end

  test "closes on a frame that does not belong to the pinned call", context do
    invalid = put_in(start_message(), ["start", "call_control_id"], "call-control-other")

    assert {:stop, :normal, {1008, "invalid media message"}, _socket} =
             TelephonyMediaSocket.handle_in(
               {JSON.encode!(invalid), opcode: :text},
               context.socket
             )

    refute_receive {:test_live_telephony_event, _event}
  end

  test "pushes an encoded egress envelope back over the same socket", context do
    message = JSON.encode!(%{"event" => "media", "media" => %{"payload" => "AQI="}})

    assert {:push, {:text, ^message}, _socket} =
             TelephonyMediaSocket.handle_info(
               {:vxpipe_telnyx_socket_send, message},
               context.socket
             )
  end

  test "drain waits for its exact mark and clear cancels older marks", context do
    assert {:ok, socket} =
             TelephonyMediaSocket.handle_in(
               {JSON.encode!(start_message()), opcode: :text},
               context.socket
             )

    first = make_ref()

    assert {:push, [{:text, mark}], socket} =
             TelephonyMediaSocket.handle_info(
               {:vxpipe_playback_command, "stream-1", :drain, self(), first},
               socket
             )

    name = JSON.decode!(mark)["mark"]["name"]
    refute_receive {:vxpipe_playback_ack, ^first, _}
    clear = make_ref()

    assert {:push, [{:text, clear_json}, {:text, after_clear}], socket} =
             TelephonyMediaSocket.handle_info(
               {:vxpipe_playback_command, "stream-1", :clear, self(), clear},
               socket
             )

    assert JSON.decode!(clear_json) == %{"event" => "clear"}
    assert_receive {:vxpipe_playback_ack, ^first, {:error, :cleared}}
    assert {:ok, socket} = TelephonyMediaSocket.handle_in(mark_message(name), socket)
    refute_receive {:vxpipe_playback_ack, ^clear, _}
    name = JSON.decode!(after_clear)["mark"]["name"]
    assert {:ok, socket} = TelephonyMediaSocket.handle_in(mark_message(name), socket)
    assert_receive {:vxpipe_playback_ack, ^clear, :ok}
    assert {:ok, _socket} = TelephonyMediaSocket.handle_in(mark_message(name), socket)
    refute_receive {:vxpipe_playback_ack, _, _}
  end

  test "a foreign stream cannot acknowledge an outstanding drain", context do
    assert {:ok, socket} =
             TelephonyMediaSocket.handle_in(
               {JSON.encode!(start_message()), opcode: :text},
               context.socket
             )

    request = make_ref()

    assert {:push, [{:text, mark}], socket} =
             TelephonyMediaSocket.handle_info(
               {:vxpipe_playback_command, "stream-1", :drain, self(), request},
               socket
             )

    name = JSON.decode!(mark)["mark"]["name"]

    assert {:stop, :normal, {1008, "invalid media message"}, _} =
             TelephonyMediaSocket.handle_in(mark_message(name, "other"), socket)

    refute_receive {:vxpipe_playback_ack, ^request, _}
  end

  test "processes playback marks while the call event dispatcher is busy", context do
    leg = context.binding.leg
    :ok = :sys.suspend(leg)

    on_exit(fn ->
      try do
        :sys.resume(leg)
      catch
        :exit, _ -> :ok
      end
    end)

    assert {:ok, socket} =
             TelephonyMediaSocket.handle_in(
               {JSON.encode!(start_message()), opcode: :text},
               context.socket
             )

    request = make_ref()

    assert {:push, [{:text, mark}], socket} =
             TelephonyMediaSocket.handle_info(
               {:vxpipe_playback_command, "stream-1", :drain, self(), request},
               socket
             )

    name = JSON.decode!(mark)["mark"]["name"]
    assert {:ok, _socket} = TelephonyMediaSocket.handle_in(mark_message(name), socket)
    assert_receive {:vxpipe_playback_ack, ^request, :ok}
    :ok = :sys.resume(leg)
  end

  test "attests only the validated stream without waiting on the leg dispatcher", context do
    tasks = start_supervised!({Task.Supervisor, name: {:global, {__MODULE__, make_ref()}}})
    socket_pid = self()

    request =
      Task.Supervisor.async_nolink(tasks, fn ->
        Vxpipe.Gateway.Telephony.TransportReadiness.snapshot(socket_pid)
      end)

    assert_receive {:vxpipe_phone_readiness, receiver, reference}

    assert {:ok, _socket} =
             TelephonyMediaSocket.handle_info(
               {:vxpipe_phone_readiness, receiver, reference},
               context.socket
             )

    assert {:ok, initial} = Task.await(request)
    assert initial.status == :preparing
    assert initial.input_track == nil

    leg = context.binding.leg
    :ok = :sys.suspend(leg)

    on_exit(fn ->
      try do
        :sys.resume(leg)
      catch
        :exit, _ -> :ok
      end
    end)

    assert {:ok, socket} =
             TelephonyMediaSocket.handle_in(
               {JSON.encode!(start_message()), opcode: :text},
               context.socket
             )

    request =
      Task.Supervisor.async_nolink(tasks, fn ->
        Vxpipe.Gateway.Telephony.TransportReadiness.snapshot(socket_pid)
      end)

    assert_receive {:vxpipe_phone_readiness, receiver, reference}

    assert {:ok, ^socket} =
             TelephonyMediaSocket.handle_info(
               {:vxpipe_phone_readiness, receiver, reference},
               socket
             )

    assert {:ok, ready} = Task.await(request)
    assert ready.status == :ready
    assert ready.resource.instance == self()
    assert ready.resource.generation == initial.resource.generation
    assert ready.resource.configuration != initial.resource.configuration
    assert ready.identity.incarnation_id == context.binding.incarnation_id
    assert ready.identity.connection_id == context.binding.client_state_leg_id
    assert ready.input_track.track_id == socket.stream_id
    assert ready.input_track.codec == :opus
    assert ready.input_track.sample_rate == 16000
    :ok = :sys.resume(leg)
  end

  defp mark_message(name, stream \\ "stream-1") do
    {JSON.encode!(%{
       "event" => "mark",
       "stream_id" => stream,
       "sequence_number" => "4",
       "mark" => %{"name" => name}
     }), opcode: :text}
  end

  defp start_message do
    %{
      "event" => "start",
      "sequence_number" => "1",
      "stream_id" => "stream-1",
      "start" => %{
        "call_control_id" => "call-control-1",
        "call_session_id" => "call-session-1",
        "client_state" => Base.encode64(JSON.encode!(%{"vxpipe_leg_id" => "leg-1"})),
        "media_format" => %{
          "encoding" => "OPUS",
          "sample_rate" => 16_000,
          "channels" => 1
        }
      }
    }
  end

  defp media_message do
    %{
      "event" => "media",
      "sequence_number" => "2",
      "stream_id" => "stream-1",
      "media" => %{
        "track" => "inbound",
        "chunk" => "1",
        "timestamp" => "0",
        "payload" => Base.encode64(<<1, 2, 3>>)
      }
    }
  end

  defp media_message(sequence, timestamp) do
    media_message()
    |> put_in(["sequence_number"], to_string(sequence))
    |> put_in(["media", "chunk"], to_string(sequence))
    |> put_in(["media", "timestamp"], to_string(timestamp))
  end

  defp media_binding(leg) do
    %MediaBinding{
      provider: :telnyx,
      service_id: "primary-phone",
      ingress_key: "ingress-primary",
      tenant_id: "tenant-demo",
      call_id: "call-demo",
      room_id: "room-demo",
      incarnation_id: "rinc-demo",
      participant_id: "part-caller",
      provider_connection_id: "voice-application-1",
      provider_call_control_id: "call-control-1",
      provider_call_leg_id: "call-leg-1",
      provider_call_session_id: "call-session-1",
      client_state_leg_id: "leg-1",
      leg: leg
    }
  end

  defp identity do
    Vxpipe.Gateway.TestTelephonyServiceRepository.configured(
      id: "primary-phone",
      ingress_key: "ingress-primary",
      scope: {:tenant, "AAAAAAAAAAAAAAAA"},
      provider: :telnyx,
      provider_connection_id: "voice-application-1",
      public_key: Base.encode64(:binary.copy(<<1>>, 32)),
      api_key: "test-key",
      public_base_url: "https://voice.example.test"
    )
  end

  defp incoming_event do
    %Event{
      kind: :incoming,
      provider: :telnyx,
      provider_event_id: "event-incoming-1",
      provider_connection_id: "voice-application-1",
      provider_call_control_id: "call-control-1",
      provider_call_leg_id: "call-leg-1",
      provider_call_session_id: "call-session-1",
      occurred_at: ~U[2026-09-11 10:39:59.000000Z],
      from: "+15550001001",
      to: "+15550001000"
    }
  end
end
