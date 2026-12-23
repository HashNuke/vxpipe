defmodule Vxpipe.Gateway.Telephony.SIP.TrunkTest do
  use ExUnit.Case, async: false

  alias Vxpipe.CallEngine.Telephony.{Answer, Dial, Event, LegReference}
  alias Vxpipe.Gateway.Telephony.{ConfiguredService, DirectOwner, MediaBinding}
  alias Vxpipe.Gateway.Telephony.SIP.{Adapter, G722, SDP, Trunk}
  alias Sipper.Message

  @ip {127, 0, 0, 1}
  @from "+15550001000"
  @to "+15550001001"
  @tenant "tenantkey1234567"

  setup do
    start_trunk(@tenant, "trunk", @from, Trunk)
  end

  defp start_trunk(tenant, trunk_id, number, child_id) do
    {:ok, socket} = :gen_udp.open(0, [:binary, ip: @ip, active: false])
    {:ok, peer} = :inet.port(socket)
    {:ok, media} = :gen_udp.open(0, [:binary, ip: @ip, active: false])
    {:ok, remote} = :inet.port(media)

    {:ok, service} =
      ConfiguredService.new(
        id: "phone",
        ingress_key: "telnyx-in",
        scope: {:tenant, tenant},
        provider: :telnyx,
        connection_type: :sip,
        provider_connection_id: trunk_id,
        outbound_number: number
      )

    trunk =
      start_supervised!(
        {Trunk,
         ingress: {__MODULE__, self()},
         service: service,
         ip: @ip,
         port: 0,
         domain: "127.0.0.1",
         peers: [{@ip, peer}],
         media_ip: @ip,
         media_ports: 28000..28019,
         remote_media_ips: [@ip],
         remote_media_ports: 1024..65535,
         numbers: [number]},
        id: child_id
      )

    %{
      socket: socket,
      trunk: trunk,
      service: service,
      media: media,
      remote: remote,
      options: service.adapter_options
    }
  end

  @tag :capture_log
  test "concurrent tenants isolate identical dialog and RTP IDs across account failure", first do
    second = start_trunk("tenantkey7654321", "other", "+15550001004", :second_trunk)

    one = accept_tenant(first, second)
    two = accept_tenant(second, first)
    refute one.port == two.port

    # Same sequence number, SSRC and payload type. Crossed sources arrive first.
    send_audio(first, two, 1, 21)
    send_audio(second, one, 1, 22)
    send_audio(first, one, 1, 11)
    assert_audio(one, 11)
    send_audio(second, two, 1, 12)
    assert_audio(two, 12)

    ref = Process.monitor(first.trunk)
    account = :sys.get_state(first.trunk).account
    Process.exit(account, :kill)
    assert_receive {:DOWN, ^ref, :process, _, :account_down}, 3000
    assert_owner_released(one)
    assert {:error, :unknown_sip_invitation} = Adapter.answer(first.options, one.answer)
    refute_received {:incoming, _, _}
    refute_received {:"$gen_call", _, {:event, %Event{kind: :ended}}}

    send_audio(second, two, 2, 13)
    assert_audio(two, 13)
    send_sip(second, Trunk.port(second.trunk), dialog_request(second, two.final, "BYE", 2))
    response(second, 200)
    assert event(:ended).remote_attempt_id == two.attempt
    assert_owner_released(two)
  end

  defp accept_tenant(c, other) do
    {:tenant, tenant} = c.service.identity.scope
    trunk = c.service.identity.provider_connection_id
    port = Trunk.port(c.trunk)
    send_sip(c, port, invite(c, c.service.outbound_number, "known"))
    response(c, 100)
    response(c, 180)
    assert_receive {:incoming, {:tenant, ^tenant}, %Event{remote_attempt_id: attempt}}, 1500

    answer = %Answer{
      leg: %LegReference{
        leg_id: "dial",
        provider_call_control_id: nil,
        remote_attempt_id: attempt
      }
    }

    assert {:error, :unknown_sip_invitation} = Adapter.answer(other.options, answer)
    assert {:ok, %{owner: owner}} = Adapter.answer(c.options, answer)
    binding = %{media_binding(attempt) | tenant_id: tenant, provider_connection_id: trunk}
    {_, monitor} = DirectOwner.attach(owner, :incoming, binding)
    final = response(c, 200)
    assert {:ok, local} = SDP.negotiate(final.body, [@ip], 28000..28019)
    send_sip(c, port, dialog_request(c, final, "ACK", 1))
    assert event(:answered).remote_attempt_id == attempt
    assert event(:media_started).provider_connection_id == trunk

    %{
      port: local.port,
      final: final,
      attempt: attempt,
      owner: owner,
      monitor: monitor,
      answer: answer
    }
  end

  defp send_audio(c, leg, sequence, byte) do
    payload = :binary.copy(<<byte>>, 160)

    packet =
      ExRTP.Packet.new(payload, sequence_number: sequence, timestamp: sequence * 160, ssrc: 456)

    :ok = :gen_udp.send(c.media, @ip, leg.port, ExRTP.Packet.encode(packet))
  end

  defp assert_audio(leg, byte) do
    frame = event(:media)
    assert frame.remote_attempt_id == leg.attempt
    assert frame.media.payload == :binary.copy(<<byte>>, 160)
  end

  defp assert_owner_released(%{owner: owner, monitor: ref, port: port}) do
    assert_receive {:DOWN, ^ref, :process, ^owner, :normal}, 2000

    for local <- [port, port + 1] do
      assert {:ok, socket} = :gen_udp.open(local, [:binary, ip: @ip])
      :gen_udp.close(socket)
    end
  end

  test "stopping a trunk releases its account and listening port", c do
    port = Trunk.port(c.trunk)
    account = :sys.get_state(c.trunk).account
    ref = Process.monitor(account)
    stop_supervised!(Trunk)
    assert_receive {:DOWN, ^ref, :process, ^account, _}, 1000
    assert {:ok, _} = :gen_udp.open(port, [:binary, ip: @ip])
  end

  test "a cancelled inbound invitation cannot be claimed after its owner exits", c do
    port = Trunk.port(c.trunk)
    invite = invite(c, @from, "pending")
    send_sip(c, port, invite)
    response(c, 100)
    response(c, 180)
    assert_receive {:incoming, _, event}, 1500

    answer = %Answer{
      leg: %LegReference{
        leg_id: "dial",
        provider_call_control_id: nil,
        remote_attempt_id: event.remote_attempt_id
      }
    }

    assert {:ok, %{owner: owner}} = Adapter.answer(c.options, answer)
    monitor = Process.monitor(owner)
    _ = :sys.get_state(owner)

    cancel =
      %{invite | method: "CANCEL"} |> Message.put("CSeq", "1 CANCEL") |> Message.set_body("")

    send_sip(c, port, cancel)
    response(c, 200)
    response(c, 487)
    assert_receive {:DOWN, ^monitor, :process, ^owner, :normal}, 2000
    assert {:error, :unknown_sip_invitation} = Adapter.answer(c.options, answer)
  end

  test "an owner lost during admission cannot crash the trunk" do
    {pid, ref} = spawn_monitor(fn -> :ok end)
    assert_receive {:DOWN, ^ref, :process, ^pid, :normal}

    assert {:error, :sip_admission_failed} =
             Vxpipe.Gateway.Telephony.SIP.Owner.submission({:ok, pid})
  end

  test "no BYE response releases the owner without certifying remote hangup", c do
    send_sip(c, Trunk.port(c.trunk), invite(c, @from, "known"))
    response(c, 100)
    response(c, 180)
    assert_receive {:incoming, _, event}, 1500
    attempt = event.remote_attempt_id

    answer = %Answer{
      leg: %LegReference{
        leg_id: "dial",
        provider_call_control_id: nil,
        remote_attempt_id: attempt
      }
    }

    assert {:ok, %{owner: owner}} = Adapter.answer(c.options, answer)
    binding = media_binding(attempt)
    handle = DirectOwner.attach(owner, :incoming, binding)
    final = response(c, 200)
    send_sip(c, Trunk.port(c.trunk), dialog_request(c, final, "ACK", 1))
    event(:answered)
    event(:media_started)
    DirectOwner.request_end(handle, binding, :hangup)
    receive_sip(c.socket, "BYE")
    {_, monitor} = handle
    assert_receive {:DOWN, ^monitor, :process, ^owner, :normal}, 6000
    refute_received {:"$gen_call", _, {:event, %Event{kind: :ended}}}
  end

  test "exhausting the media pool fails before sending another INVITE", c do
    dial = %Dial{leg_id: "dial", from: @from, to: @to, answering_machine_detection: :disabled}

    for _ <- 1..10 do
      assert {:ok, _} = Adapter.dial(c.options, dial)
    end

    assert {:error, :sip_admission_failed} = Adapter.dial(c.options, dial)
    assert {:error, :timeout} = :gen_udp.recv(c.socket, 0, 100)
  end

  for {status, phrase, reason, declined} <- [
        {486, "Busy Here", :busy, false},
        {603, "Decline", :failed, true},
        {487, "Request Terminated", :failed, false},
        {503, "Service Unavailable", :failed, false},
        {480, "Temporarily Unavailable", :failed, false}
      ] do
    test "SIP #{status} releases its media without an answered event", c do
      dial = %Dial{leg_id: "dial", from: @from, to: @to, answering_machine_detection: :disabled}
      assert {:ok, %{owner: owner, remote_attempt_id: attempt}} = Adapter.dial(c.options, dial)
      DirectOwner.attach(owner, :outgoing, media_binding(attempt))
      {port, invite} = receive_sip(c.socket, "INVITE")

      response =
        Message.response(invite, unquote(status), unquote(phrase))
        |> Message.put("To", Message.get(invite, "To") <> ";tag=busy")

      send_sip(c, port, response)
      receive_sip(c.socket, "ACK")
      ended = event(:ended)
      assert %{end_reason: unquote(reason), callee_declined?: unquote(declined)} = ended
      assert ended.connection_failed? == unquote(status) in [480, 503]
      refute_received {:"$gen_call", _, {:event, %Event{kind: :answered}}}
    end
  end

  @tag :integration
  test "SIPp answers an outbound transfer destination and confirms BYE", c do
    {:ok, peer} = :inet.port(c.socket)
    :gen_udp.close(c.socket)

    server =
      Task.async(fn ->
        System.cmd(
          "sipp",
          [
            "-sn",
            "uas",
            "-i",
            "127.0.0.1",
            "-mi",
            "127.0.0.1",
            "-p",
            to_string(peer),
            "-m",
            "1",
            "-timeout",
            "10s",
            "-nostdin"
          ],
          stderr_to_stdout: true
        )
      end)

    dial = %Dial{leg_id: "dial", from: @from, to: @to, answering_machine_detection: :disabled}
    assert {:ok, %{owner: owner, remote_attempt_id: attempt}} = Adapter.dial(c.options, dial)
    binding = media_binding(attempt)
    handle = DirectOwner.attach(owner, :outgoing, binding)
    event(:answered)
    event(:media_started)
    DirectOwner.request_end(handle, binding, :hangup)
    assert %{end_reason: :hangup} = event(:ended)
    assert {_, 0} = Task.await(server, 11000)
  end

  test "a rejected room releases its own ringing attempt immediately", c do
    send_sip(c, Trunk.port(c.trunk), invite(c, @from, "rejected"))
    response(c, 100)
    response(c, 180)
    assert_receive {:incoming, _, event}, 1500

    assert {:error, _} =
             Vxpipe.Gateway.IncomingCallAdmission.end_leg(
               c.service,
               %{event | remote_attempt_id: "stale"},
               nil,
               :failed
             )

    assert {:ok, %{status: :accepted}} =
             Vxpipe.Gateway.IncomingCallAdmission.end_leg(c.service, event, nil, :failed)

    response(c, 603)
  end

  test "an answered wideband leg opens return RTP with encoded silence", c do
    original = Application.fetch_env(:vxpipe_gateway, :sip_wideband)
    Application.put_env(:vxpipe_gateway, :sip_wideband, [:telnyx])

    on_exit(fn ->
      case original do
        {:ok, value} -> Application.put_env(:vxpipe_gateway, :sip_wideband, value)
        :error -> Application.delete_env(:vxpipe_gateway, :sip_wideband)
      end
    end)

    dial = %Dial{leg_id: "dial", from: @from, to: @to, answering_machine_detection: :disabled}
    assert {:ok, %{owner: owner, remote_attempt_id: attempt}} = Adapter.dial(c.options, dial)
    DirectOwner.attach(owner, :outgoing, media_binding(attempt))
    {port, invite} = receive_sip(c.socket, "INVITE")
    assert invite.body =~ "G722/8000"
    {:ok, peer} = :inet.port(c.socket)

    response =
      Message.response(invite, 200, "OK")
      |> Message.put("To", Message.get(invite, "To") <> ";tag=peer")
      |> Message.put("Contact", "<sip:peer@127.0.0.1:#{peer}>")
      |> Message.set_body(SDP.description(@ip, c.remote, 101, nil, 1, [:g722]), "application/sdp")

    send_sip(c, port, response)
    receive_sip(c.socket, "ACK")
    event(:answered)
    event(:media_started)
    assert {:ok, {@ip, _, raw}} = :gen_udp.recv(c.media, 0, 800)
    assert {:ok, %{payload_type: 9, payload: payload} = initial} = ExRTP.Packet.decode(raw)
    assert {:ok, encoder} = G722.open()
    assert {:ok, ^payload} = G722.encode(encoder, <<0::5120>>)
    Port.close(encoder)

    send(owner, {:sip_pcm, attempt, <<0::5120>>, nil})
    assert {:ok, {@ip, _, second}} = :gen_udp.recv(c.media, 0, 800)
    assert {:ok, %{payload_type: 9} = next} = ExRTP.Packet.decode(second)
    assert_continuity(initial, next)
  end

  test "a transferred phone leg negotiates audio and sends BYE only for its own end command", c do
    dial = %Dial{leg_id: "dial", from: @from, to: @to, answering_machine_detection: :disabled}
    assert {:error, :caller_id_rejected} = Adapter.dial(c.options, %{dial | from: @to})

    assert {:ok, %{owner: owner, remote_attempt_id: attempt, status: :accepted}} =
             Adapter.dial(c.options, dial)

    binding = media_binding(attempt)
    handle = DirectOwner.attach(owner, :outgoing, binding)
    {port, invite} = receive_sip(c.socket, "INVITE")
    assert invite.request_uri == "sip:#{@to}@127.0.0.1"
    assert Message.get(invite, "From") =~ @from
    assert {:ok, local} = SDP.negotiate(invite.body, [@ip], 28000..28019)
    {:ok, peer} = :inet.port(c.socket)

    response =
      Message.response(invite, 200, "OK")
      |> Message.put("To", Message.get(invite, "To") <> ";tag=peer")
      |> Message.put("Contact", "<sip:peer@127.0.0.1:#{peer}>")
      |> Message.set_body(SDP.description(@ip, c.remote, 101), "application/sdp")

    assert {:error, :timeout} = :gen_udp.recv(c.media, 0, 40)
    :ok = :gen_udp.send(c.socket, @ip, port, Message.encode(response))
    receive_sip(c.socket, "ACK")
    assert %Event{remote_attempt_id: ^attempt} = event(:answered)
    assert %Event{stream_id: stream} = event(:media_started)
    # A symmetric peer may withhold the greeting until it sees return RTP.
    assert {:ok, {@ip, source, first}} = :gen_udp.recv(c.media, 0, 800)
    assert source == local.port
    assert {:ok, initial} = ExRTP.Packet.decode(first)
    assert initial.payload_type == 0
    assert initial.payload == :binary.copy(<<255>>, 160)
    {:ok, control} = :gen_udp.open(c.remote + 1, [:binary, ip: @ip, active: false])
    audio = :binary.copy(<<127>>, 160)

    :ok =
      :gen_udp.send(
        c.media,
        @ip,
        local.port,
        ExRTP.Packet.encode(
          ExRTP.Packet.new(audio, sequence_number: 1, timestamp: 160, ssrc: 456)
        )
      )

    assert_receive {:"$gen_call", pending,
                    {:event, %Event{kind: :media, media: %{payload: ^audio}}}},
                   2000

    send(owner, {:sip_audio, stream, audio})
    assert {:ok, {@ip, _, raw}} = :gen_udp.recv(c.media, 0, 1500)
    assert {:ok, %{payload: ^audio} = next} = ExRTP.Packet.decode(raw)
    assert_continuity(initial, next)
    GenServer.reply(pending, :ok)
    token = make_ref()
    epoch = make_ref()

    scope = %{
      token: token,
      deadline_ms: System.monotonic_time(:millisecond) + 2000,
      reply_to: self(),
      active_epoch: epoch
    }

    send(owner, {:vxpipe_sts_source_hold, scope})
    assert_receive {:vxpipe_sts_source_hold_ack, ^token, {:ok, _}}, 1000
    send(owner, {:vxpipe_sts_source_arm, scope})
    assert_receive {:vxpipe_sts_source_arm_ack, ^token, {:ok, ^epoch}}, 1000

    for sequence <- [3, 2] do
      packet =
        ExRTP.Packet.new(audio, ssrc: 456, sequence_number: sequence, timestamp: sequence * 160)

      :ok = :gen_udp.send(c.media, @ip, local.port, ExRTP.Packet.encode(packet))
    end

    assert %{media: %{sequence_number: 2, source_epoch: ^epoch, received_at: time}} =
             event(:media)

    assert is_integer(time)
    assert %{media: %{sequence_number: 3}} = event(:media)
    mark = make_ref()
    send(owner, {:vxpipe_playback_command, stream, :briefing_drain, self(), mark})
    assert_receive {:vxpipe_playback_ack, ^mark, :ok}

    digit =
      ExRTP.Packet.new(<<1, 128, 0, 160>>,
        payload_type: 101,
        ssrc: 456,
        timestamp: 640,
        sequence_number: 4
      )

    :ok = :gen_udp.send(c.media, @ip, local.port, ExRTP.Packet.encode(digit))
    assert %{digit: "1", briefing_receipt: ^mark, provider_event_id: first} = event(:dtmf)
    assert first == "#{stream}:4"

    repeat = %{digit | sequence_number: 5}
    next = %{digit | sequence_number: 6, timestamp: 960}
    :ok = :gen_udp.send(c.media, @ip, local.port, ExRTP.Packet.encode(repeat))
    :ok = :gen_udp.send(c.media, @ip, local.port, ExRTP.Packet.encode(next))
    assert %{digit: "1", provider_event_id: second} = event(:dtmf)
    assert second == "#{stream}:6"

    reoffer =
      Message.request("INVITE", Sipper.Dialog.remote_target(invite))
      |> Message.add("Via", "SIP/2.0/UDP 127.0.0.1:#{peer};branch=z9hG4bKreoffer;rport")
      |> Message.add("From", Message.get(response, "To"))
      |> Message.add("To", Message.get(invite, "From"))
      |> Message.add("Call-ID", Message.get(invite, "Call-ID"))
      |> Message.add("CSeq", "200 INVITE")
      |> Message.add("Max-Forwards", "70")
      |> Message.add("Contact", Message.get(response, "Contact"))
      |> Message.set_body(SDP.description(@ip, c.remote, 101), "application/sdp")

    send_sip(c, port, reoffer)
    response(c, 100)
    response(c, 488)
    ack = %{reoffer | method: "ACK"} |> Message.put("CSeq", "200 ACK") |> Message.set_body("")
    send_sip(c, port, ack)
    send(owner, {:telephony_end, self(), "stale", :hangup})
    assert {:error, :timeout} = :gen_udp.recv(c.socket, 0, 80)
    DirectOwner.request_end(handle, binding, :hangup)
    {port, bye} = receive_sip(c.socket, "BYE")
    assert {:ok, {@ip, _, report}} = :gen_udp.recv(control, 0, 1000)

    assert {:ok,
            [
              %ExRTCP.Packet.SenderReport{
                packet_count: 2,
                octet_count: 320,
                reports: [%{ssrc: 456, total_lost: 0}]
              },
              %ExRTCP.Packet.SourceDescription{},
              %ExRTCP.Packet.Goodbye{}
            ]} = ExRTCP.CompoundPacket.decode(report)

    :ok = :gen_udp.send(c.socket, @ip, port, Message.encode(Message.response(bye, 200, "OK")))
    assert %{end_reason: :hangup} = event(:ended)
    {^owner, monitor} = handle
    assert_receive {:DOWN, ^monitor, :process, ^owner, :normal}, 2000
  end

  def handle_event(observer, service, event, nil) do
    send(observer, {:incoming, service.identity.scope, event})
    :ok
  end

  test "an incoming INVITE must match a provisioned number and the exact answer attempt", c do
    port = Trunk.port(c.trunk)
    unknown = invite(c, @to, "unknown")
    send_sip(c, port, unknown)
    response(c, 100)
    response(c, 603)
    refute_received {:incoming, _, _}
    request = invite(c, @from, "known")
    send_sip(c, port, request)
    response(c, 100)
    response(c, 180)

    assert_receive {:incoming, {:tenant, @tenant},
                    %Event{kind: :incoming, from: @to, to: @from, remote_attempt_id: attempt} =
                      event},
                   1500

    assert Event.valid?(event)
    send_sip(c, port, request)
    response(c, 180)
    refute_received {:incoming, _, _}

    answer = %Answer{
      leg: %LegReference{
        leg_id: "dial",
        provider_call_control_id: nil,
        remote_attempt_id: attempt
      }
    }

    assert {:error, _} = Adapter.answer(Keyword.put(c.options, :tenant, "other"), answer)
    assert {:ok, %{owner: owner}} = Adapter.answer(c.options, answer)
    {_, monitor} = DirectOwner.attach(owner, :incoming, media_binding(attempt))
    final = response(c, 200)
    assert {:ok, %{dtmf: 101} = local} = SDP.negotiate(final.body, [@ip], 28000..28019)
    early = ExRTP.Packet.new(:binary.copy(<<127>>, 160), ssrc: 456) |> ExRTP.Packet.encode()
    :ok = :gen_udp.send(c.media, @ip, local.port, early)
    refute_received {:"$gen_call", _, {:event, _}}
    send_sip(c, port, dialog_request(c, final, "ACK", 1))
    event(:answered)
    event(:media_started)
    assert {:error, :timeout} = :gen_udp.recv(c.media, 0, 40)
    refute_receive {:"$gen_call", _, {:event, %Event{kind: :media}}}, 150
    send_sip(c, port, dialog_request(c, final, "BYE", 2))
    response(c, 200)
    assert %{end_reason: :hangup} = event(:ended)
    assert_receive {:DOWN, ^monitor, :process, ^owner, :normal}, 2000
  end

  defp invite(c, target, id) do
    {:ok, peer} = :inet.port(c.socket)

    Message.request("INVITE", "sip:#{target}@127.0.0.1")
    |> Message.add("Via", "SIP/2.0/UDP 127.0.0.1:#{peer};branch=z9hG4bK#{id};rport")
    |> Message.add("From", "<sip:#{@to}@example.test>;tag=caller")
    |> Message.add("To", "<sip:#{target}@127.0.0.1>")
    |> Message.add("Call-ID", id)
    |> Message.add("CSeq", "1 INVITE")
    |> Message.add("Max-Forwards", "70")
    |> Message.add("Contact", "<sip:caller@127.0.0.1:#{peer}>")
    |> Message.set_body(SDP.description(@ip, c.remote, 101), "application/sdp")
  end

  defp dialog_request(c, final, method, seq) do
    template = invite(c, @from, method)

    %{template | request_uri: Sipper.Dialog.remote_target(final), method: method}
    |> Message.put("To", Message.get(final, "To"))
    |> Message.put("Call-ID", "known")
    |> Message.put("CSeq", "#{seq} #{method}")
    |> Message.set_body("")
  end

  defp send_sip(c, port, message), do: :gen_udp.send(c.socket, @ip, port, Message.encode(message))

  defp response(c, status) do
    assert {:ok, {@ip, _, raw}} = :gen_udp.recv(c.socket, 0, 2000)
    assert %{status: ^status} = message = Message.parse!(raw)
    message
  end

  defp assert_continuity(initial, next) do
    assert next.ssrc == initial.ssrc
    assert next.sequence_number == rem(initial.sequence_number + 1, 65_536)
    assert Integer.mod(next.timestamp - initial.timestamp, 4_294_967_296) in 160..2_147_483_647
  end

  defp media_binding(attempt) do
    %MediaBinding{
      leg: self(),
      tenant_id: @tenant,
      service_id: "phone",
      provider: :telnyx,
      call_id: "call",
      room_id: "room",
      incarnation_id: "inc",
      participant_id: "person",
      ingress_key: "telnyx-in",
      provider_connection_id: "trunk",
      provider_call_control_id: nil,
      provider_call_leg_id: nil,
      provider_call_session_id: nil,
      client_state_leg_id: "dial",
      remote_attempt_id: attempt,
      connection_type: "sip",
      direct_profile: Adapter
    }
  end

  defp receive_sip(socket, method) do
    assert {:ok, {@ip, port, raw}} = :gen_udp.recv(socket, 0, 3000)
    assert %{method: ^method} = message = Message.parse!(raw)
    {port, message}
  end

  defp event(kind) do
    assert_receive {:"$gen_call", from, {:event, %Event{kind: ^kind} = event}}, 2000
    GenServer.reply(from, :ok)
    assert Event.valid?(event)
    event
  end
end
