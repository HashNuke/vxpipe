defmodule Vxpipe.Gateway.Integration.SIP.CarrierTest do
  use ExUnit.Case, async: false

  alias Vxpipe.CallEngine.Telephony.{Answer, Dial, Event, LegReference}
  alias Vxpipe.Gateway.Telephony.{ConfiguredService, MediaBinding}
  alias Vxpipe.CallEngine.Media.AudioOutputFrame
  alias Vxpipe.Gateway.Media.AudioOutput
  alias Vxpipe.Gateway.Telephony.MediaChildrenSupervisor
  alias Vxpipe.Gateway.TestSIPCall
  alias Vxpipe.Gateway.Telephony.SIP.{Adapter, Configuration, Registration, Trunk}

  @moduletag capture_log: [level: :warning]
  @moduletag timeout: 45_000

  @behaviour Sipper.CredentialResolver
  @impl true
  def fetch_password(id) do
    Agent.get(__MODULE__, &Map.fetch(&1, id), 500)
  end

  @tag :live_sip_registration
  test "the QA login registers over verified TLS and removes the binding without a call" do
    assert System.get_env("VXPIPE_LIVETESTS_RUNNER") == "1"
    input = :stdio |> IO.read(:line) |> JSON.decode!()
    credential = qa_credential(input)
    {:ok, ip} = :inet.parse_ipv4strict_address(String.to_charlist(input["ip"]))
    config = %{domain: "sip.telnyx.eu", peers: [{{185, 246, 41, 140}, 5061}], ip: ip, port: 25061}

    account =
      start_supervised!({Sipper, Registration.settings(config, credential)}, restart: :temporary)

    {:ok, binding} = Sipper.register(account, expires: 120, contact_profile: :legacy_tls)

    try do
      registration_event(binding, :registered)
      :ok = Sipper.refresh(binding)
      registration_event(binding, :refreshed)

      case Sipper.listen(account, self(),
             binding: binding,
             peers: [{{185, 246, 41, 140}, 5061}],
             routing: :loose_proxy
           ) do
        {:ok, _} -> :ok
        _ -> flunk("Encrypted inbound SIP is unavailable. No number was routed.")
      end
    after
      if Sipper.unregister(binding) == :ok, do: registration_event(binding, :ended)
      Sipper.close(account)
    end
  end

  defp qa_credential(input) do
    init = fn ->
      Process.flag(:sensitive, true)
      %{}
    end

    start_supervised!(%{id: __MODULE__, start: {Agent, :start_link, [init, [name: __MODULE__]]}})

    login = Map.fetch!(input, "login")
    id = Map.fetch!(input, "trunk")
    username = Map.fetch!(login, "username")
    Agent.update(__MODULE__, &Map.put(&1, id, login["password"]))
    service = "sip:sip.telnyx.eu"

    Sipper.Credential.new!(
      scope: :origin,
      service: service,
      realm: "sip.telnyx.eu",
      username: username,
      source: {:resolver, __MODULE__, id}
    )
  end

  defp registration_event(binding, event) do
    receive do
      {:sipper_registration, ^binding, {:ending, :remove}} when event == :ended ->
        registration_event(binding, :ended)

      {:sipper_registration, ^binding, {:ended, :removed}} when event == :ended ->
        :ok

      {:sipper_registration, ^binding, {^event, _}} when event in [:registered, :refreshed] ->
        :ok

      {:sipper_registration, ^binding, {:ended, {_, %Sipper.Error{} = error}}} ->
        flunk("TLS registration failed at #{error.stage} (#{error.kind}, status #{error.status})")

      {:sipper_registration, ^binding, _} ->
        flunk("Unexpected registration outcome")
    after
      10_000 -> flunk("Timed out waiting for TLS registration #{event}")
    end
  end

  # The runner executes this phase before the normal webhook tests.
  # The only destination is the one dedicated inbound DID on this QA trunk.
  @tag :live_sip
  test "the QA trunk routes an outbound call back through its dedicated inbound DID" do
    carrier(:answer)
  end

  @tag :live_sip_cancel
  test "the QA trunk cancels a ringing call before the inbound side answers" do
    carrier(:cancel)
  end

  defp carrier(mode) do
    assert System.get_env("VXPIPE_LIVETESTS_RUNNER") == "1"

    setup = IO.read(:stdio, :line)
    assert is_binary(setup), "use bin/livetests run --only live_sip for automatic setup"

    %{
      "stop" => stop,
      "trunk" => trunk,
      "ip" => ip,
      "origin" => origin,
      "destination" => destination
    } = input = JSON.decode!(setup)

    # Telnyx Europe signaling and published RTP networks from https://sip.telnyx.com/
    options =
      Configuration.trunk!(%{
        "tenant" => "tenantkey1234567",
        "service" => "qa-sip",
        "profile" => "telnyx_tls",
        "trunk" => trunk,
        "domain" => "sip.telnyx.eu",
        "bind" => [ip, 25061],
        "peers" => [["185.246.41.140", 5061], ["185.246.41.141", 5061]],
        "numbers" => [destination],
        "media_ip" => ip,
        "media_ports" => [28000, 28019],
        "remote_media_ips" => ~w(
        36.255.198.128/25 50.114.136.128/25 50.114.144.0/21
        64.16.226.0/24 64.16.227.0/24 64.16.228.0/24 64.16.229.0/24 64.16.230.0/24
        64.16.248.0/24 64.16.249.0/24 103.115.244.128/25 103.115.247.0/24
        185.246.41.128/25 185.246.42.128/28 185.246.43.0/24
      ),
        "remote_media_ports" => [16384, 32768]
      })

    service = start_trunk(Keyword.put(options, :credential, qa_credential(input)), origin)
    check_call(service, service, origin, destination, stop, mode)
  end

  @tag :integration
  @tag :tmp_dir
  test "loopback plays the replacement turn after interruption and releases both owners", %{
    tmp_dir: dir
  } do
    loopback(dir, :answer)
  end

  @tag :integration
  @tag :tmp_dir
  test "loopback cancels a claimed invitation before media attachment", %{tmp_dir: dir} do
    loopback(dir, :cancel)
  end

  @tag :integration
  @tag :tmp_dir
  test "loopback SIP owners require SRTP in both directions", %{tmp_dir: dir} do
    loopback(dir, :answer, :srtp)
  end

  defp loopback(dir, mode, media \\ :loopback) do
    origin = "+15550001111"
    destination = "+15550001112"
    [a, b] = Vxpipe.Gateway.TestSIPCaller.ports(2)
    caller = local_trunk("caller", origin, a, b, media)
    receiver = local_trunk("receiver", destination, b, a, media)
    check_call(caller, receiver, origin, destination, Path.join(dir, "stop"), mode)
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

    start_supervised!({Trunk, [service: service, ingress: {__MODULE__, self()}] ++ options},
      id: options[:name]
    )

    service
  end

  defp check_call(caller, receiver, origin, destination, stop, mode) do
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
      binding = binding(caller, outgoing, "qa-out", guard)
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
      exercise(mode, guard, receiver, incoming, outgoing)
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
  defp exercise(:cancel, guard, _receiver, _incoming, _outgoing) do
    :ok = TestSIPCall.hangup(guard, "qa-out")
    assert_receive {:sip_event, %Event{leg_id: "qa-out", kind: :ended, end_reason: :hangup}}, 5000
  end

  defp exercise(:answer, guard, receiver, incoming, outgoing) do
    inbound = binding(receiver, incoming, "qa-in", guard)
    :ok = TestSIPCall.attach(guard, :incoming, incoming.owner, inbound)

    for kind <- [:answered, :media_started], id <- ["qa-in", "qa-out"] do
      assert_receive {:sip_event, %Event{kind: ^kind, leg_id: ^id}}, 5000
    end

    exchange_audio(incoming, outgoing)
    :ok = TestSIPCall.hangup(guard, "qa-in")

    for id <- ["qa-in", "qa-out"] do
      assert_receive {:sip_event, %Event{leg_id: ^id, kind: :ended, end_reason: :hangup}}, 5000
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
    {:ok, pcm} = Vxpipe.Providers.Twilio.PCMU.Codec.decode(tone)
    samples = for <<sample::binary-size(2) <- pcm>>, into: <<>>, do: sample <> sample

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

  defp binding(service, submission, id, guard) do
    config = service.adapter_options

    %MediaBinding{
      leg: guard,
      tenant_id: config[:tenant],
      service_id: config[:service],
      provider: :telnyx,
      call_id: id,
      room_id: id,
      incarnation_id: id,
      participant_id: id,
      ingress_key: "qa-in",
      provider_connection_id: config[:trunk],
      provider_call_control_id: nil,
      provider_call_leg_id: nil,
      provider_call_session_id: nil,
      client_state_leg_id: id,
      remote_attempt_id: submission.remote_attempt_id,
      connection_type: "sip",
      direct_profile: Adapter
    }
  end
end
