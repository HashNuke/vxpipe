defmodule Vxpipe.Gateway.Telephony.SIP.RegistrationTest do
  use ExUnit.Case, async: true
  alias Vxpipe.Calls.SIPCredentials
  alias Vxpipe.Gateway.Telephony.SIP.Registration

  @tenant "tenantkey1234567"
  @service "qa-sip"
  @id "62ca306d-8a57-472f-a9f9-0919166f9c4a"
  @domain "sip.telnyx.eu"
  @peer {{185, 246, 41, 140}, 5061}

  def sip_credentials(agent, @tenant, @service, {:fetch, @id}), do: Agent.get(agent, & &1)
  def sip_credentials(_, _, _, _), do: {:error, :provider_credential_unavailable}

  test "Telnyx requests ten minutes with a 90 percent refresh and a three minute TLS keepalive" do
    options = Registration.options()
    assert options[:expires] == 600
    assert options[:refresh] == {:percent, 90}
    assert options[:keepalive] == {:crlf, 180}
    assert options[:contact_profile] == :explicit_tls_transport
  end

  test "private PBX registration refreshes without requiring a CRLF pong" do
    options = Registration.options(:asterisk)
    refute Keyword.has_key?(options, :keepalive)
    assert options[:expires] == 120
    assert options[:refresh] == {:percent, 50}
    assert options[:contact_profile] == :explicit_tls_transport
    assert Registration.options(:telnyx) == Registration.options()
  end

  test "signing rereads the bound login, including rotation and revocation" do
    login = %SIPCredentials{username: "testLogin", password: "example1"}
    store = start_supervised!({Agent, fn -> {:ok, login} end})
    options = [telephony_service_repository: {__MODULE__, store}]
    assert {:ok, credential} = Registration.credential(@tenant, @service, @id, options)
    assert credential.username == login.username
    refute inspect(credential) =~ login.password
    assert {:resolver, Registration, @id} = credential.source
    assert {:ok, "example1"} = Registration.fetch_password(@id)
    assert :error = Registration.fetch_password("other")
    Agent.update(store, fn _ -> {:ok, %{login | password: "example2"}} end)
    assert {:ok, "example2"} = Registration.fetch_password(@id)
    Agent.update(store, fn _ -> {:ok, %{login | username: "otherLogin"}} end)
    assert :error = Registration.fetch_password(@id)
    Agent.update(store, fn _ -> {:error, :provider_credential_unavailable} end)
    assert :error = Registration.fetch_password(@id)

    config = %{
      service: %{outbound_number: "+15550001000"},
      domain: @domain,
      peers: [@peer],
      ip: {192, 0, 2, 1},
      port: 25061
    }

    settings = Registration.settings(config, credential)
    account = settings[:account]
    assert account[:transport] == :tls
    assert account[:profile] == :digest_md5_tls
    assert account[:dialog_routing] == :pinned_proxy
    assert account[:calling_number] == "+15550001000"
    assert account[:aor] == "sip:testLogin@sip.telnyx.eu"
    assert account[:registrar] == account[:outbound_proxy]
    assert account[:next_hop] == @peer
    assert Enum.map(account[:credentials], & &1.scope) == [:origin, :proxy]
  end

  test "only a transport outage advances to a fresh regional binding" do
    alias Vxpipe.Gateway.Telephony.SIP.TelnyxRegistrar
    [first, second] = peers = TelnyxRegistrar.peers("us")

    for failure <- [:rejected, :unreachable, :sip_listener_unavailable] do
      assert {:stop, ^failure} = TelnyxRegistrar.connect(peers, fn ^first -> {:stop, failure} end)
    end

    assert {:ok, ^second} =
             TelnyxRegistrar.connect(peers, fn
               ^first -> {:stop, :network}
               ^second -> {:ok, second}
             end)

    assert {:stop, :network} = TelnyxRegistrar.connect(peers, fn _ -> {:stop, :network} end)
    assert :network = Registration.failure(Sipper.Error.new(:transport, :register))
    assert :unreachable = Registration.failure(Sipper.Error.new(:tls_identity, :register))
  end
end
