defmodule Vxpipe.Gateway.Telephony.SIP.AsteriskTransportTest do
  use ExUnit.Case, async: true

  alias Vxpipe.Gateway.Telephony.SIP.{Registration, Supervisor}

  @moduletag :integration
  @loopback {127, 0, 0, 1}

  # Inspect the TCP peer before the TLS handshake. No REGISTER, credentials or
  # media leave this fixture. Asterisk routes requests back on this same flow.
  test "a private registration advertises its actual outbound TLS port" do
    {:ok, listener} = :gen_tcp.listen(0, ip: @loopback, active: false)
    {:ok, peer} = :inet.sockname(listener)

    config = %{
      provider: :asterisk,
      peers: [peer],
      ip: @loopback,
      domain: "pbx.example.test",
      username: "library",
      ca_file: "unused"
    }

    credential =
      Sipper.Credential.new!(
        scope: :origin,
        service: "sip:" <> config.domain,
        realm: config.domain,
        username: "library",
        source: {:resolver, __MODULE__, "local"}
      )

    settings = Registration.settings(config, credential)
    {"127.0.0.1", advertised} = settings[:advertised]
    # Loopback exercises the bind only. Private routing requires a real RFC 1918 peer.
    settings = Keyword.update!(settings, :account, &Keyword.drop(&1, [:tls, :dialog_routing]))

    spec = Elixir.Supervisor.child_spec({Sipper, settings}, restart: :temporary)
    {:ok, account} = DynamicSupervisor.start_child(Supervisor, spec)

    try do
      {:ok, _} = Sipper.register(account, Registration.options())
      {:ok, connection} = :gen_tcp.accept(listener, 2000)
      assert {:ok, {@loopback, ^advertised}} = :inet.peername(connection)
      :gen_tcp.close(connection)
    after
      :gen_tcp.close(listener)
      Sipper.close(account, 2500)
    end
  end

  test "a silent regional endpoint permits fallback after the grant deadline" do
    {:ok, listener} = :gen_tcp.listen(0, ip: @loopback, active: false)
    {:ok, peer} = :inet.sockname(listener)
    config = %{domain: "sip.telnyx.com", peers: [peer], ip: @loopback, port: 25061}

    credential =
      Sipper.Credential.new!(
        scope: :origin,
        service: "sip:" <> config.domain,
        realm: config.domain,
        username: "test",
        source: {:resolver, __MODULE__, "local"}
      )

    settings = Registration.settings(config, credential)
    account = start_supervised!({Sipper, settings}, restart: :temporary)

    try do
      assert {:error, :network} = Registration.listen(account, [peer], :telnyx, 50)
    after
      :gen_tcp.close(listener)
      Sipper.close(account, 2500)
    end
  end

  def fetch_password(_), do: :error
end
