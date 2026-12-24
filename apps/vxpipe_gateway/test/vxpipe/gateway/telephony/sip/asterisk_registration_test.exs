defmodule Vxpipe.Gateway.Telephony.SIP.AsteriskRegistrationTest do
  use ExUnit.Case, async: true
  alias Vxpipe.CallEngine.Telephony.OutboundLegRequest
  alias Vxpipe.Calls.{AsteriskService, SIPAccounts}
  alias Vxpipe.Gateway.Telephony.{ConfiguredService, LegRegistry, OutgoingLegDialer}
  alias Vxpipe.Gateway.Telephony.SIP.{Asterisk, Registration}
  alias Vxpipe.Gateway.Telephony.SIP.Asterisk.{Directory, Login, Server}

  @host "pbx.example.test"
  @id "abcde007-1234-4304-9d43-000000000022"
  @tenant "tenantkey1234567"
  @public %{
    id: @id,
    tenant_key: @tenant,
    version: 1,
    credential_revision: 1,
    name: "Library",
    service: "asterisk_" <> @id,
    server: @host,
    port: 5061,
    username: "library",
    auth: "authenticate",
    extension: "2001"
  }
  @entry %{
    "server" => @host,
    "port" => 5061,
    "ip" => "172.20.0.2",
    "bind" => "172.20.0.1",
    "ca_file" => "/example/ca.crt",
    "media_ports" => [28000, 28019],
    "remote_media_ports" => [18000, 18100]
  }

  def sip_accounts(store, :active), do: Agent.get(store, & &1)
  def sip_accounts(store, {:resolve, @tenant, @id}), do: Agent.get(store, & &1)

  test "authorization is pinned to the current tenant, revision and TLS peer" do
    {:ok, peer} = Server.lookup(Server.parse!([@entry]), @host, 5061)
    account = struct!(SIPAccounts, Map.put(@public, :password, "fixture"))
    store = start_supervised!({Agent, fn -> {:ok, account} end})
    options = [telephony_service_repository: {__MODULE__, store}]

    assert {:ok, credential} = Login.credential(@public, peer, options)
    assert credential.username == "authenticate"
    assert credential.realm == @host
    assert {:resolver, Login, original} = credential.source
    assert {:ok, "fixture"} = Login.fetch_password(original)
    assert :error = Login.fetch_password("other")
    config = Map.merge(peer, %{provider: :asterisk, username: @public.username})
    settings = Registration.settings(config, credential)
    refute inspect(settings) =~ account.password
    assert settings[:ip] == {172, 20, 0, 1}
    sip = settings[:account]
    assert sip[:aor] == "sip:library@pbx.example.test"
    assert sip[:next_hop] == {{172, 20, 0, 2}, 5061}
    assert sip[:transport] == :tls
    assert sip[:tls] == [trust: {:cacertfile, peer.ca_file}]
    assert sip[:outbound_proxy] == sip[:registrar]
    assert sip[:dialog_routing] == :private_pbx
    refute sip[:calling_number]

    Agent.update(store, fn _ -> {:ok, %{account | version: 2, name: "Renamed"}} end)
    assert {:ok, "fixture"} = Login.fetch_password(original)

    for change <- [
          %{tenant_key: "other"},
          %{version: 2, credential_revision: 2},
          %{username: "other"},
          %{server: "other"},
          %{auth: nil},
          %{port: 5062}
        ] do
      Agent.update(store, fn _ -> {:ok, Map.merge(account, change)} end)
      assert :error = Login.fetch_password(original)
    end

    Agent.update(store, fn _ -> {:ok, %{account | version: 2, credential_revision: 2}} end)

    assert {:ok, rotated} =
             Login.credential(%{@public | version: 2, credential_revision: 2}, peer, options)

    assert {:resolver, Login, replacement} = rotated.source
    assert {:ok, "fixture"} = Login.fetch_password(replacement)
    assert :error = Login.fetch_password(original)

    Agent.update(store, fn _ -> {:error, :sip_account_not_found} end)
    assert :error = Login.fetch_password(replacement)
    assert :error = Login.fetch_password(original)
  end

  test "an outbound INVITE can answer a PBX origin challenge and acknowledge its numeric Contact" do
    {:ok, peer} = Server.lookup(Server.parse!([@entry]), @host, 5061)
    assert {:ok, credential} = Login.credential(@public, peer, [])
    config = Map.merge(peer, %{provider: :asterisk, username: @public.username})
    account = Registration.settings(config, credential)[:account]

    # Sipper strips origin credentials from managed calls in proxy-only mode.
    assert account[:profile] == :digest_md5_tls
    assert account[:dialog_routing] == :private_pbx
    assert account[:tls_source_port] == :advertised
    assert account[:registrar] == "sip:pbx.example.test"
    assert account[:outbound_proxy] == account[:registrar]
    assert account[:next_hop] == {{172, 20, 0, 2}, 5061}
    assert Registration.target(config, "1002") == "sip:1002@172.20.0.2:5061"
    assert Registration.target(%{config | peers: []}, "1002") == :error
    assert Registration.target(%{config | peers: peer.peers ++ peer.peers}, "1002") == :error

    invite = %{credential | service: "sip:172.20.0.2:5061"}
    assert credential in account[:credentials]
    assert invite in account[:credentials]
    assert Sipper.Credential.valid?(invite)

    assert Registration.target(%{provider: :telnyx, domain: "carrier.test"}, "+15550000000") ==
             "sip:+15550000000@carrier.test"
  end

  test "signed ACK and BYE retain the verified TLS hop for the private PBX Contact" do
    {:ok, peer} = Server.lookup(Server.parse!([@entry]), @host, 5061)
    assert {:ok, credential} = Login.credential(@public, peer, [])
    config = Map.merge(peer, %{provider: :asterisk, username: @public.username})
    account = Registration.settings(config, credential)[:account]
    target = Registration.target(config, "1002")

    policy = %{
      dialog_routing: Keyword.get(account, :dialog_routing, :standard),
      socket: account[:next_hop],
      proxy: Sipper.URI.parse(account[:outbound_proxy]),
      origin: Sipper.URI.parse(target)
    }

    invite =
      Sipper.Message.request("INVITE", target)
      |> Sipper.Message.add("From", "<#{account[:aor]}>;tag=caller")
      |> Sipper.Message.add("To", "<#{target}>")
      |> Sipper.Message.add("Call-ID", "private-qa")
      |> Sipper.Message.add("CSeq", "2 INVITE")

    for transport <- ["tls", "TLS"], signed <- [true, false] do
      contact = "sip:172.20.0.2:5061;transport=" <> transport

      response =
        Sipper.Message.response(200, "OK")
        |> Sipper.Message.add("To", "<#{target}>;tag=pbx")
        |> Sipper.Message.add("Contact", "<#{contact}>")

      assert Sipper.SecureRoute.single_contact?(response)
      dialog = Sipper.Dialog.from_response(invite, response)
      assert {:ok, ^dialog, route} = Sipper.SecureRoute.plan(dialog, policy, signed)
      assert Sipper.Dialog.request(dialog, "BYE").request_uri == contact
      assert route[:tls_reference] == @host
      assert route[:destination] == account[:next_hop]
      assert route[:dialog_proxy] == account[:outbound_proxy]
      assert Sipper.SecureRoute.supports_hop?(Sipper.URI.parse(route[:dialog_proxy]), :tls)
    end

    for contact <- [
          "sip:172.20.0.3:5061;transport=tls",
          "sip:172.20.0.2:5062;transport=tls",
          "sip:172.20.0.2:5061;transport=udp",
          "sip:172.20.0.2:5061;transport=tls;maddr=172.20.0.3"
        ] do
      dialog = %Sipper.Dialog{remote_target: contact}
      assert {:error, :secure_route_required} = Sipper.SecureRoute.plan(dialog, policy, true)
    end

    dialog = %Sipper.Dialog{remote_target: "sip:172.20.0.2:5061;transport=tls"}

    for other <- [
          %{policy | socket: {{172, 20, 0, 3}, 5061}},
          %{policy | proxy: nil},
          %{policy | dialog_routing: :pinned_proxy},
          %{policy | origin: Sipper.URI.parse("sip:1002@pbx.example.test")}
        ] do
      assert {:error, :secure_route_required} = Sipper.SecureRoute.plan(dialog, other, false)
    end
  end

  test "explicit and implicit authentication usernames identify the same login" do
    {:ok, peer} = Server.lookup(Server.parse!([@entry]), @host, 5061)
    account = struct!(SIPAccounts, Map.put(@public, :password, "fixture"))
    store = start_supervised!({Agent, fn -> {:ok, account} end})
    options = [telephony_service_repository: {__MODULE__, store}]

    for {original, edited} <- [{nil, @public.username}, {@public.username, nil}] do
      public = %{@public | auth: original}
      assert {:ok, credential} = Login.credential(public, peer, options)
      assert {:resolver, Login, key} = credential.source
      Agent.update(store, fn _ -> {:ok, %{account | auth: edited, version: 2}} end)
      assert {:ok, "fixture"} = Login.fetch_password(key)
    end
  end

  test "the direct profile refuses cross-account credentials" do
    snapshot = AsteriskService.snapshot(@tenant, Map.put(@public, :public_id, @id))
    assert {:ok, %{adapter: Asterisk.Profile}} = ConfiguredService.from_snapshot(snapshot, nil)
    mixed = %{snapshot.service | sip_credential_id: "another"}

    assert {:error, :invalid_telephony_service_configuration} =
             ConfiguredService.from_snapshot(%{snapshot | service: mixed}, nil)
  end

  test "the selected private transfer cannot reach a carrier or a previous registration" do
    snapshot = AsteriskService.snapshot(@tenant, Map.put(@public, :public_id, @id))
    assert {:ok, service} = ConfiguredService.from_snapshot(snapshot, nil)

    request = %OutboundLegRequest{
      tenant_id: @tenant,
      actor_id: "actor",
      call_id: "call",
      room_id: "room",
      incarnation_id: "instance",
      participant_id: "agent",
      service_id: @public.service,
      from: @id,
      to: "1002",
      service_reference: service.identity.service_reference
    }

    assert {:ok, usage} = OutgoingLegDialer.identify("leg", request, service, [])
    assert {:ok, dial, _} = OutgoingLegDialer.prepare("leg", request, service, nil, self(), usage)
    assert dial.from == @id and dial.to == "1002"
    assert dial.callback_url == nil and dial.media_url == nil

    stale = %{request.service_reference | configuration_revision: "stale"}

    for {req, srv} <- [
          {%{request | service_reference: stale}, service},
          {request, %{service | identity: %{service.identity | provider: :telnyx}}},
          {%{request | purpose: :initial, room_owner: self(), attempt_id: make_ref()}, service}
        ] do
      assert {:error, :invalid_outbound_telephony_request} =
               OutgoingLegDialer.identify("leg", req, srv, [])
    end
  end

  test "reconciliation retries approved registrations, retains workers on outages and retires revoked revisions" do
    store = start_supervised!({Agent, fn -> {:ok, [@public]} end})
    options = [telephony_service_repository: {__MODULE__, store}]
    http = [telephony: options]
    assert [] == Directory.children([], http)
    [{Directory, args}] = Directory.children([@entry], http)
    # The application may already own the registered directory on a configured host.
    directory =
      start_supervised!(%{id: Directory, start: {GenServer, :start_link, [Directory, args, []]}})

    _ = :sys.get_state(directory)
    key = {Asterisk, @tenant, @id}
    assert [{worker, _}] = Registry.lookup(LegRegistry, key)
    assert :unreachable == Asterisk.registration_status("other", @id)
    assert {:error, :unavailable} = Vxpipe.Gateway.Telephony.SIP.Trunk.port(worker)
    assert :unreachable == Asterisk.registration_status(@tenant, @id)
    monitor = Process.monitor(worker)
    refresh(store, directory, {:error, :repository_unavailable})
    assert [{^worker, :unreachable}] = Registry.lookup(LegRegistry, key)
    refresh(store, directory, {:ok, [%{@public | version: 2, extension: "2002"}]})
    assert [{^worker, :unreachable}] = Registry.lookup(LegRegistry, key)
    assert :sys.get_state(worker).config[:numbers] == ["2002"]
    send(worker, {:DOWN, make_ref(), :process, self(), :normal})
    assert {:error, :unavailable} = Vxpipe.Gateway.Telephony.SIP.Trunk.port(worker)
    refresh(store, directory, {:ok, [%{@public | version: 3, credential_revision: 2}]})
    assert_receive {:DOWN, ^monitor, :process, ^worker, _}
    refresh(store, directory, {:ok, [%{@public | version: 3, credential_revision: 2}]})
    assert [{replacement, _}] = Registry.lookup(LegRegistry, key)
    replacement_monitor = Process.monitor(replacement)
    refresh(store, directory, {:ok, [%{@public | server: "other", version: 3}]})
    assert_receive {:DOWN, ^replacement_monitor, :process, ^replacement, _}
    assert [] == Registry.lookup(LegRegistry, key)
  end

  test "retirement waits for the last owned dialog and ignores unrelated monitor messages" do
    alias Vxpipe.Gateway.Telephony.SIP.Trunk
    first = make_ref()
    last = make_ref()
    state = %{draining: true, dialogs: MapSet.new([first, last])}

    assert {:noreply, ^state} =
             Trunk.handle_info({:DOWN, make_ref(), :process, self(), :normal}, state)

    assert {:noreply, next} = Trunk.handle_info({:DOWN, first, :process, self(), :normal}, state)
    assert {:stop, :normal, _} = Trunk.handle_info({:DOWN, last, :process, self(), :normal}, next)
  end

  test "authentication failures stay distinct from network failures" do
    assert :park == Registration.retry(:rejected, 1000)
    assert Registration.retry(:unreachable, 30_000) in 15_000..30_000
    assert :rejected == Registration.failure(Sipper.Error.new(:auth_rejected, :register))
    assert :rejected == Registration.failure(Sipper.Error.new(:protocol, :register, status: 403))
    assert :unreachable == Registration.failure(Sipper.Error.new(:tls_handshake, :register))
  end

  defp refresh(store, directory, contents) do
    Agent.update(store, fn _ -> contents end)
    send(directory, :refresh)
    _ = :sys.get_state(directory)
  end
end
