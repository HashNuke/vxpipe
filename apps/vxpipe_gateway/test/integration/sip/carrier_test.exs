defmodule Vxpipe.Gateway.Integration.SIP.CarrierTest do
  use ExUnit.Case, async: false

  alias Vxpipe.CallEngine.Telephony.{Answer, Dial, Event, LegReference}
  alias Vxpipe.Gateway.Telephony.ConfiguredService
  alias Vxpipe.CallEngine.Media.AudioOutputFrame
  alias Vxpipe.Gateway.Media.AudioOutput
  alias Vxpipe.Gateway.Telephony.MediaChildrenSupervisor
  alias Vxpipe.Gateway.{TestSIPCall, TestSIPCarrier}
  alias Vxpipe.Gateway.Telephony.SIP.{Adapter, Registration, TelnyxRegistrar, Trunk}

  @moduletag capture_log: [level: :warning]
  @moduletag timeout: 45_000

  @tag :live_sip_udp
  @tag timeout: 100_000
  test "an isolated public UDP credential requires an explicit MD5 exception" do
    assert System.get_env("VXPIPE_LIVETESTS_RUNNER") == "1"
    input = :stdio |> IO.read(:line) |> JSON.decode!()
    credential = TestSIPCarrier.credential(input, input["trunk"])
    {:ok, ip} = :inet.parse_ipv4strict_address(String.to_charlist(input["ip"]))
    {domain, [{peer, _} | _]} = TestSIPCarrier.registrar(input)

    for profile <- [:standard, :digest_md5_unencrypted] do
      config = [
        transport: :udp,
        profile: profile,
        aor: "sip:#{credential.username}@#{domain}",
        registrar: "sip:" <> domain,
        next_hop: {peer, 5060},
        credentials: [credential]
      ]

      account =
        start_supervised!({Sipper, [admin: self(), ip: ip, account: config]},
          id: profile,
          restart: :temporary
        )

      try do
        {:ok, binding} = Sipper.register(account, expires: 120)

        if profile == :standard do
          receive do
            {:sipper_registration, ^binding, {:ended, {:failed, %Sipper.Error{status: 401}}}} ->
              :ok

            {:sipper_registration, ^binding, {:registered, _}} ->
              Sipper.unregister(binding)
              flunk("The provider accepted the standard profile")

            {:sipper_registration, ^binding,
             {:ended, {_, %Sipper.Error{kind: kind, status: status}}}} ->
              flunk("Standard UDP registration returned #{kind} (#{status})")
          after
            35_000 -> flunk("No UDP challenge received")
          end
        else
          registration_event(binding, :registered, 35_000)
          :ok = Sipper.refresh(binding)
          registration_event(binding, :refreshed)
          :ok = Sipper.unregister(binding)
          :ok = registration_event(binding, :ended)
        end
      after
        Sipper.close(account)
      end
    end
  end

  @tag :live_sip_registration
  @tag timeout: 620_000
  test "the QA login registers over verified TLS and removes the binding without a call" do
    assert System.get_env("VXPIPE_LIVETESTS_RUNNER") == "1"
    input = :stdio |> IO.read(:line) |> JSON.decode!()
    credential = TestSIPCarrier.credential(input, input["trunk"])
    {:ok, ip} = :inet.parse_ipv4strict_address(String.to_charlist(input["ip"]))
    {domain, peers} = TestSIPCarrier.registrar(input)

    if input["mode"] == "failover" do
      failover(ip, domain, List.last(peers), credential)
    else
      register(input, ip, domain, hd(peers), credential)
    end
  end

  # Reserve a local port without listening. Only the real secondary can receive SIP.
  defp failover(ip, domain, secondary, credential) do
    {:ok, socket} = :socket.open(:inet, :stream, :tcp)

    try do
      :ok = :socket.bind(socket, %{family: :inet, addr: ip, port: 0})
      {:ok, %{port: port}} = :socket.sockname(socket)

      result =
        TelnyxRegistrar.connect([{ip, port}, secondary], fn peer ->
          config = %{domain: domain, peers: [peer], ip: ip, port: 25061}
          settings = Registration.settings(config, credential)
          account = start_supervised!({Sipper, settings}, id: peer, restart: :temporary)

          try do
            case Registration.listen(account, [peer], :telnyx) do
              {:ok, binding, _} ->
                assert :ok = Registration.unregister(binding)
                {:ok, peer}

              {:error, reason} ->
                {:stop, reason}
            end
          after
            assert :ok = Sipper.close(account)
          end
        end)

      assert result == {:ok, secondary}
    after
      :socket.close(socket)
    end
  end

  defp register(input, ip, domain, peer, credential) do
    config = %{domain: domain, peers: [peer], ip: ip, port: 25061}
    settings = Registration.settings(config, credential)

    settings =
      if input["mode"] == "compatible" do
        Keyword.update!(settings, :account, &Keyword.put(&1, :tls, allow_tls_1_2: true))
      else
        settings
      end

    account =
      start_supervised!({Sipper, settings}, restart: :temporary)

    automatic? = input["mode"] == "intervals"
    options = Registration.options()
    options = if automatic?, do: options, else: Keyword.delete(options, :refresh)

    try do
      {:ok, binding} = Sipper.register(account, options)
      grant = registration_event(binding, :registered)

      if automatic? do
        IO.puts("Telnyx SIP registration granted for #{grant.expires} seconds")
        assert grant.expires in 1..600
        next = registration_event(binding, :refreshed, grant.expires * 900 + 15_000)
        first_sent = grant.expires_at_ms - grant.expires * 1000
        next_sent = next.expires_at_ms - next.expires * 1000
        assert_in_delta next_sent - first_sent, grant.expires * 900, 5_000
      else
        :ok = Sipper.refresh(binding)
        registration_event(binding, :refreshed)
      end

      case Sipper.listen(account, self(),
             binding: binding,
             peers: [peer],
             routing: :loose_proxy
           ) do
        {:ok, _} -> :ok
        _ -> flunk("Encrypted inbound SIP is unavailable. No number was routed.")
      end

      assert :ok = Sipper.unregister(binding)
      assert :ok = registration_event(binding, :ended)
    after
      assert :ok = Sipper.close(account)
    end
  end

  defp registration_event(binding, event, timeout \\ 10_000) do
    receive do
      {:sipper_registration, ^binding, {:ending, :remove}} when event == :ended ->
        registration_event(binding, :ended)

      {:sipper_registration, ^binding, {:ended, :removed}} when event == :ended ->
        :ok

      {:sipper_registration, ^binding, {^event, info}} when event in [:registered, :refreshed] ->
        info

      {:sipper_registration, ^binding, {:lost, %Sipper.Error{kind: kind}}} ->
        flunk("TLS registration lost (#{kind})")

      {:sipper_registration, ^binding, {:ended, {_, %Sipper.Error{} = error}}} ->
        flunk("TLS registration failed at #{error.stage} (#{error.kind}, status #{error.status})")

      {:sipper_registration, ^binding, _} ->
        flunk("Unexpected registration outcome")
    after
      timeout -> flunk("Timed out waiting for TLS registration #{event}")
    end
  end

  # The runner executes this phase before the normal webhook tests.
  # The only destination is the one dedicated inbound DID on this QA trunk.
  @tag :live_sip
  test "the QA trunk routes an outbound call back through its dedicated inbound DID" do
    carrier(carrier_mode(System.get_env("VXPIPE_SIP_TEST_CODEC", "pcmu")))
  end

  @tag :live_sip_cancel
  test "the QA trunk cancels a ringing call before the inbound side answers" do
    carrier(:cancel)
  end

  @tag :live_sip_loss
  test "a registration expiry notification drains both active encrypted dialogs" do
    carrier_mode("pcmu")
    carrier(:loss)
  end

  # Byte-for-byte PCMU controls must not depend on the deployment preference.
  defp carrier_mode(codec) when codec in ["g722", "pcmu"] do
    old = Application.fetch_env!(:vxpipe_gateway, :sip_wideband)
    enabled = if codec == "g722", do: [:telnyx], else: []
    Application.put_env(:vxpipe_gateway, :sip_wideband, enabled)
    on_exit(fn -> Application.put_env(:vxpipe_gateway, :sip_wideband, old) end)
    if codec == "g722", do: :wideband, else: :answer
  end

  defp carrier(mode) do
    %{config: options, origin: origin, destination: destination, stop: stop} =
      TestSIPCarrier.read()

    {service, trunk} = start_trunk(options, origin)
    exercise = if mode == :loss, do: {:loss, trunk}, else: mode
    check_call(service, service, origin, destination, stop, exercise)
  end

  @tag :integration
  @tag :tmp_dir
  test "loopback plays the replacement turn after interruption and releases both owners", %{
    tmp_dir: dir
  } do
    loopback(dir, carrier_mode("pcmu"))
  end

  @tag :integration
  @tag :tmp_dir
  test "loopback cancels a claimed invitation before media attachment", %{tmp_dir: dir} do
    loopback(dir, :cancel)
  end

  @tag :integration
  @tag :tmp_dir
  test "loopback SIP owners require SRTP in both directions", %{tmp_dir: dir} do
    loopback(dir, carrier_mode("pcmu"), :srtp)
  end

  @tag :integration
  @tag :tmp_dir
  test "encrypted G722 dialog preserves upper-band audio both ways", %{tmp_dir: dir} do
    loopback(dir, carrier_mode("g722"), :srtp)
  end

  @tag :integration
  @tag :tmp_dir
  test "disabling wideband preserves active audio and the next call uses PCMU on the same trunks",
       %{tmp_dir: dir} do
    origin = "+15550001111"
    destination = "+15550001112"
    [a, b] = Vxpipe.Gateway.TestSIPCaller.ports(2)
    {caller, _} = local_trunk("caller", origin, a, b, :srtp)
    {receiver, _} = local_trunk("receiver", destination, b, a, :srtp)
    :wideband = carrier_mode("g722")
    check_call(caller, receiver, origin, destination, Path.join(dir, "first"), :rollback)
    stop_supervised!(TestSIPCall)
    check_call(caller, receiver, origin, destination, Path.join(dir, "second"), :answer)
  end

  defp loopback(dir, mode, media \\ :loopback) do
    origin = "+15550001111"
    destination = "+15550001112"
    [a, b] = Vxpipe.Gateway.TestSIPCaller.ports(2)
    {caller, _} = local_trunk("caller", origin, a, b, media)
    {receiver, _} = local_trunk("receiver", destination, b, a, media)
    scope = if mode == :answer, do: quality_scope()
    check_call(caller, receiver, origin, destination, Path.join(dir, "stop"), mode, scope)
    if scope, do: assert_measurements(scope.call_id)
  end

  defp local_trunk(name, number, port, peer, media) do
    ip = {127, 0, 0, 1}

    start_trunk(
      [
        name: name,
        media: media,
        tenant: "tenantkey1234567",
        trunk: name,
        ip: ip,
        port: port,
        domain: "127.0.0.1",
        peers: [{ip, peer}],
        media_ip: ip,
        media_ports: 28000..28019,
        remote_media_ips: [ip],
        remote_media_ports: 28000..28019,
        numbers: [number]
      ],
      number
    )
  end

  defp start_trunk(options, origin) do
    {:ok, service} =
      ConfiguredService.new(
        id: options[:name],
        provider: :telnyx,
        scope: {:tenant, options[:tenant]},
        connection_type: :sip,
        provider_connection_id: options[:trunk],
        outbound_number: origin,
        ingress_key: "qa-in"
      )

    service =
      if options[:credential] do
        %{
          service
          | adapter_options:
              Keyword.put(service.adapter_options, :sip_credential_id, options[:trunk])
        }
      else
        service
      end

    pid =
      start_supervised!({Trunk, [service: service, ingress: {__MODULE__, self()}] ++ options},
        id: options[:name],
        restart: :temporary
      )

    {service, pid}
  end

  defp quality_scope do
    plan = Vxpipe.CallEngine.CallVariablesFixture.resolved_plan()
    plan = %{plan | tenant_id: "tenantkey1234567"}

    archive = [
      enabled: true,
      writer: {__MODULE__, self()},
      maximum_pending_facts: 16,
      retry_delay_ms: 10,
      drain_timeout_ms: 2000
    ]

    assert {:ok, room} = Vxpipe.CallEngine.TestCallStartup.start_call(plan, archive: archive)
    caller = Map.fetch!(plan.participants, plan.entry_caller)

    %{
      tenant_id: plan.tenant_id,
      call_id: plan.call_id,
      room_id: plan.room_id,
      incarnation_id: room.incarnation_id,
      participant_id: caller.participant_id
    }
  end

  def write(owner, %Vxpipe.CallEngine.AudioQuality{} = record) do
    send(owner, {:quality, record.call_id, record.snapshot})
    :ok
  end

  def write(_, _), do: :ok

  defp assert_measurements(call) do
    for leg <- ["qa-in", "qa-out"] do
      assert_receive {:quality, ^call,
                      %{
                        leg_id: ^leg,
                        direction: :inbound,
                        final: true,
                        transport: :sip,
                        observation: :local,
                        partial: false,
                        received: received,
                        expected: expected,
                        missing: 0
                      }},
                     2000

      assert received == expected and is_integer(received) and received > 0
    end
  end

  defp check_call(caller, receiver, origin, destination, stop, mode, scope \\ nil) do
    assert origin != destination
    guard = start_supervised!({TestSIPCall, {self(), stop}})

    dial = %Dial{
      leg_id: "qa-out",
      from: origin,
      to: destination,
      answering_machine_detection: :disabled
    }

    try do
      assert {:ok, outgoing} = Adapter.dial(caller.adapter_options, dial)

      binding =
        TestSIPCarrier.binding(caller, outgoing, "qa-out", guard) |> Map.merge(scope || %{})

      :ok = TestSIPCall.attach(guard, :outgoing, outgoing.owner, binding)

      attempt =
        receive do
          {:incoming, ^destination, ^origin, attempt} ->
            attempt

          {:incoming, _, _, _} ->
            flunk("unexpected incoming identity")

          {:sip_event, %Event{kind: :ended, end_reason: reason}} ->
            flunk("SIP call ended before inbound delivery (#{inspect(reason)})")

          :unconfirmed_sip_end ->
            flunk("SIP owner stopped before inbound delivery")
        after
          15000 -> flunk("no matching Telnyx INVITE within 15 seconds")
        end

      answer = %Answer{
        leg: %LegReference{
          leg_id: "qa-in",
          provider_call_control_id: nil,
          remote_attempt_id: attempt
        }
      }

      assert {:ok, incoming} = Adapter.answer(receiver.adapter_options, answer)
      owners = for leg <- [incoming, outgoing], do: Process.monitor(leg.owner)
      exercise(mode, guard, receiver, incoming, outgoing, scope)
      for ref <- owners, do: assert_receive({:DOWN, ^ref, :process, _, :normal}, 5000)

      assert {:error, :unknown_sip_invitation} = Adapter.answer(receiver.adapter_options, answer)
      refute_received {:sip_event, %Event{kind: :answered}}
    catch
      kind, reason ->
        if TestSIPCall.close(guard) != :ok, do: IO.warn("SIP teardown unconfirmed")
        :erlang.raise(kind, reason, __STACKTRACE__)
    end

    assert :ok = TestSIPCall.close(guard)
  end

  # Answer claims the invitation. Only attaching it sends the final response.
  defp exercise(:cancel, guard, _receiver, _incoming, _outgoing, _scope) do
    :ok = TestSIPCall.hangup(guard, "qa-out")
    assert_receive {:sip_event, %Event{leg_id: "qa-out", kind: :ended, end_reason: :hangup}}, 5000
  end

  defp exercise(mode, guard, receiver, incoming, outgoing, scope) do
    inbound =
      TestSIPCarrier.binding(receiver, incoming, "qa-in", guard) |> Map.merge(scope || %{})

    :ok = TestSIPCall.attach(guard, :incoming, incoming.owner, inbound)

    for kind <- [:answered, :media_started], id <- ["qa-in", "qa-out"] do
      assert_receive {:sip_event, %Event{kind: ^kind, leg_id: ^id}}, 5000
    end

    if mode == :rollback, do: Application.put_env(:vxpipe_gateway, :sip_wideband, [])

    if mode in [:wideband, :rollback] do
      exchange_wideband(incoming, outgoing)
      end_dialogs(:answer, guard)
    else
      exchange_audio(incoming, outgoing)
      end_dialogs(mode, guard)
    end
  end

  defp end_dialogs(:answer, guard) do
    :ok = TestSIPCall.hangup(guard, "qa-in")

    for id <- ["qa-in", "qa-out"] do
      assert_receive {:sip_event, %Event{leg_id: ^id, kind: :ended, end_reason: :hangup}}, 5000
    end
  end

  defp end_dialogs({:loss, trunk}, _) do
    # Inject only the expiry notification, leaving the verified TLS socket
    # available for real BYEs. The runner independently checks both CDRs.
    ref = Process.monitor(trunk)
    binding = :sys.get_state(trunk).registration
    send(trunk, {:sipper_registration, binding, {:lost, :expired}})
    assert_receive {:DOWN, ^ref, :process, ^trunk, :registration_lost}, 5000

    for id <- ["qa-in", "qa-out"] do
      assert_receive {:sip_event, %Event{leg_id: ^id, kind: :ended}}, 5000
    end
  end

  # Both carrier legs need an active RTP source before testing the return path.
  defp exchange_wideband(incoming, outgoing) do
    streams = [
      {start_output(incoming), "qa-out", 5000, 4500},
      {start_output(outgoing), "qa-in", 6000, 5500}
    ]

    for {stream, _, initial, _} <- streams, do: play(stream, "wide", wide_tone(initial), 150)
    deadline = System.monotonic_time(:millisecond) + 2500
    for {_, target, initial, _} <- streams, do: await_frequency(target, initial, deadline)

    for {{output, _} = stream, _, _, replacement} <- streams do
      assert {:ok, elapsed} = AudioOutput.interrupt(output, "wide", self())
      assert elapsed in 20..2980
      play(stream, "replacement", wide_tone(replacement), 25)
    end

    for {{output, _}, target, _, replacement} <- streams do
      await_frequency(target, replacement, System.monotonic_time(:millisecond) + 2000)
      assert_receive {:vxpipe_audio_playback, ^output, "replacement", {:completed, 500}}, 1500
    end
  end

  defp wide_tone(frequency) do
    for i <- 0..319,
        into: <<>>,
        do: <<round(9000 * :math.sin(i * frequency * :math.pi() / 8000))::signed-little-16>>
  end

  defp await_frequency(target, frequency, deadline, frames \\ 0) do
    remaining = deadline - System.monotonic_time(:millisecond)
    assert remaining > 0, "wideband tone unavailable"

    receive do
      {:sip_event, %Event{leg_id: ^target, kind: :media, media: packet}} ->
        assert %{codec: :linear16, sample_rate: 16000, payload: <<_::5120>>} = packet
        samples = for <<n::signed-little-16 <- packet.payload>>, do: n

        power =
          for f <- [&:math.sin/1, &:math.cos/1], reduce: 0 do
            acc ->
              component =
                samples
                |> Enum.with_index()
                |> Enum.map(fn {sample, i} -> sample * f.(i * frequency * :math.pi() / 8000) end)
                |> Enum.sum()

              acc + component * component
          end

        if power < 320_000 * 320_000, do: await_frequency(target, frequency, deadline, frames + 1)
    after
      remaining -> flunk("missing wideband audio on #{target} after #{frames} frames")
    end
  end

  defp exchange_audio(incoming, outgoing) do
    # Distinct PCMU tones prove both directions and exclude silence and local echoes.
    low = :binary.copy(<<255, 167, 158, 167, 255, 39, 30, 39>>, 20)
    high = :binary.copy(<<255, 158, 255, 30>>, 40)
    replacement = :binary.copy(<<158, 158, 30, 30>>, 40)
    first = start_output(incoming)
    second = start_output(outgoing)

    play(first, "initial", low, 150)
    play(second, "initial", high, 150)
    await_tones(%{"qa-out" => low, "qa-in" => high}, System.monotonic_time(:millisecond) + 3000)

    for {output, _} <- [first, second] do
      assert_receive {:vxpipe_audio_playback, ^output, "initial", :started}, 1500
      assert {:ok, elapsed} = AudioOutput.interrupt(output, "initial", self())
      assert elapsed in 20..2980
    end

    {output, _} = first
    play(first, "resumed", replacement, 25)
    await_tones(%{"qa-out" => replacement}, System.monotonic_time(:millisecond) + 2000)
    assert_receive {:vxpipe_audio_playback, ^output, "resumed", {:completed, 500}}, 1500
    refute_received {:sip_event, %Event{leg_id: "qa-out", kind: :media, media: %{payload: ^low}}}
  end

  defp start_output(leg) do
    id = leg.remote_attempt_id
    {:ok, pipelines} = Adapter.media_pipelines()
    start_supervised!({MediaChildrenSupervisor, connection_id: id})

    output =
      start_supervised!(
        {AudioOutput,
         connection_id: id,
         tenant_id: "tenantkey1234567",
         room_id: "qa",
         incarnation_id: "qa",
         participant_id: id,
         owner: self(),
         room_format: %{sample_rate: 16_000, channels: 1, frame_samples: 320},
         pipeline: pipelines.direct_output,
         playback_clearer: pipelines.playback_clearer,
         pipeline_supervisor: MediaChildrenSupervisor,
         pipeline_options: [socket_owner: leg.owner, stream_id: id]}
      )

    assert :ok = AudioOutput.start_pipeline(output)
    {output, id}
  end

  defp play({output, id}, turn, tone, frames) do
    # Duplicate each decoded sample for the 16 kHz room input. The peer must
    # recover the original 8 kHz PCMU bytes after the real output pipeline.
    samples =
      if byte_size(tone) == 640 do
        tone
      else
        {:ok, pcm} = Vxpipe.Providers.Twilio.PCMU.Codec.decode(tone)
        for <<sample::binary-size(2) <- pcm>>, into: <<>>, do: sample <> sample
      end

    frame = %AudioOutputFrame{
      tenant_id: "tenantkey1234567",
      room_id: "qa",
      incarnation_id: "qa",
      participant_id: "agent",
      connection_id: id,
      command_id: turn,
      correlation_id: turn,
      codec: :linear16,
      sample_rate: 16_000,
      channels: 1,
      byte_order: :little,
      payload: :binary.copy(samples, frames),
      reply_to: self()
    }

    assert :ok = AudioOutput.await_ready(output)
    assert :ok = AudioOutput.push(output, frame)
    assert :ok = AudioOutput.finish(output, turn, self())
  end

  defp await_tones(expected, _) when map_size(expected) == 0, do: :ok

  defp await_tones(expected, deadline) do
    remaining = max(0, deadline - System.monotonic_time(:millisecond))

    receive do
      {:sip_event, %Event{leg_id: id, kind: :media, media: packet}} ->
        pending = if expected[id] == packet.payload, do: Map.delete(expected, id), else: expected
        await_tones(pending, deadline)
    after
      remaining -> flunk("missing test audio on #{inspect(Map.keys(expected))}")
    end
  end

  def handle_event(observer, _, event, nil) do
    send(observer, {:incoming, event.to, event.from, event.remote_attempt_id})
    :ok
  end
end
