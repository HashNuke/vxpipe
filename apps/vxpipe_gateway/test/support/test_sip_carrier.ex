defmodule Vxpipe.Gateway.TestSIPCarrier do
  @moduledoc "Script-provisioned QA trunk and guarded caller for direct and room checks."
  import ExUnit.Assertions
  import ExUnit.Callbacks, only: [start_supervised!: 1]
  alias Vxpipe.CallEngine.Telephony.Dial
  alias Vxpipe.Gateway.Telephony.MediaBinding
  alias Vxpipe.Gateway.Telephony.SIP.{Adapter, Configuration, TelnyxRegistrar}
  alias Vxpipe.Gateway.TestSIPCall

  @behaviour Sipper.CredentialResolver
  @impl true
  def fetch_password(id) do
    Agent.get(__MODULE__, &Map.fetch(&1, id), 500)
  end

  def registrar(input) do
    region = Map.get(input, "region", "eu")
    [first, second] = TelnyxRegistrar.peers(region)

    peers =
      case Map.get(input, "role", "primary") do
        "primary" -> [first, second]
        "secondary" -> [second]
      end

    {TelnyxRegistrar.domain(region), peers}
  end

  def credential(input, id) do
    init = fn ->
      Process.flag(:sensitive, true)
      %{}
    end

    start_supervised!(%{id: __MODULE__, start: {Agent, :start_link, [init, [name: __MODULE__]]}})

    login = Map.fetch!(input, "login")
    username = Map.fetch!(login, "username")
    Agent.update(__MODULE__, &Map.put(&1, id, login["password"]))
    {domain, _} = registrar(input)
    service = "sip:" <> domain

    Sipper.Credential.new!(
      scope: :origin,
      service: service,
      realm: domain,
      username: username,
      source: {:resolver, __MODULE__, id}
    )
  end

  def read(login_id \\ nil) do
    {carrier, input} = read_input("tenantkey1234567", "qa-sip")
    options = Configuration.trunk!(carrier.config)
    login = credential(input, login_id || options[:trunk])
    %{carrier | config: Keyword.put(options, :credential, login)}
  end

  def with_published_call(tenant, service, run) do
    Process.flag(:sensitive, true)
    {carrier, input} = read_input(tenant, service)
    %{"username" => username, "password" => password} = Map.fetch!(input, "login")
    {:ok, login} = Vxpipe.Calls.SIPCredentials.new(username, password)
    with_guard(Map.put(carrier, :login, login), run)
  end

  defp read_input(tenant, service) do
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

    assert origin != destination, "the two QA numbers must be distinct"
    {domain, peers} = registrar(input)
    # Telnyx signaling and published RTP networks from https://sip.telnyx.com/
    config = %{
      "tenant" => tenant,
      "service" => service,
      "profile" => "telnyx_tls",
      "trunk" => trunk,
      "region" => Map.get(input, "region", "eu"),
      "domain" => domain,
      "bind" => [ip, 25061],
      "peers" => Enum.map(peers, fn {ip, port} -> [to_string(:inet.ntoa(ip)), port] end),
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
    }

    {%{config: config, origin: origin, destination: destination, stop: stop}, input}
  end

  def with_room_call(run) do
    id = Vxpipe.Calls.PublicId.uuid()
    carrier = Map.put(read(id), :login_id, id)
    with_guard(carrier, run)
  end

  defp with_guard(carrier, run) do
    guard = start_supervised!({TestSIPCall, {self(), carrier.stop}})

    try do
      run.(Map.put(carrier, :guard, guard))
    catch
      kind, reason ->
        if TestSIPCall.close(guard) != :ok, do: IO.warn("SIP teardown unconfirmed")
        :erlang.raise(kind, reason, __STACKTRACE__)
    end

    assert :ok = TestSIPCall.close(guard)
  end

  def dial_room(carrier, service) do
    dial = %Dial{
      leg_id: "qa-out",
      from: carrier.origin,
      to: carrier.destination,
      answering_machine_detection: :disabled
    }

    {:ok, outgoing} = Adapter.dial(service.adapter_options, dial)
    binding = binding(service, outgoing, "qa-out", carrier.guard)
    :ok = TestSIPCall.attach(carrier.guard, :outgoing, outgoing.owner, binding)
    :carrier
  end

  def binding(service, submission, id, guard) do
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
