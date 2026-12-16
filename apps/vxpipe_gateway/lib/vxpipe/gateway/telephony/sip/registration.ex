defmodule Vxpipe.Gateway.Telephony.SIP.Registration do
  @moduledoc false
  @behaviour Sipper.CredentialResolver
  alias Vxpipe.Calls.SIPCredentials
  alias Vxpipe.Gateway.Telephony.LegRegistry

  @domain "sip.telnyx.eu"
  @service "sip:" <> @domain

  def credential(tenant, name, id, options) do
    Registry.unregister(LegRegistry, {__MODULE__, id})

    with {:ok, %SIPCredentials{username: username}} <-
           SIPCredentials.fetch(tenant, name, id, options),
         {:ok, _} <-
           Registry.register(LegRegistry, {__MODULE__, id}, {tenant, name, username, options}) do
      Sipper.Credential.new(
        scope: :origin,
        service: @service,
        realm: @domain,
        username: username,
        source: {:resolver, __MODULE__, id}
      )
    end
  end

  @impl true
  def fetch_password(id) do
    with [{_, {tenant, name, username, options}}] <-
           Registry.lookup(LegRegistry, {__MODULE__, id}),
         {:ok, %SIPCredentials{username: ^username, password: password}} <-
           SIPCredentials.fetch(tenant, name, id, options) do
      {:ok, password}
    else
      _ -> :error
    end
  end

  @spec options() :: [Sipper.register_option()]
  def options do
    [expires: 600, refresh: {:percent, 90}, keepalive: {:crlf, 180}, contact_profile: :legacy_tls]
  end

  def listen(pid, peers) do
    with {:ok, binding} <- Sipper.register(pid, options()),
         :ok <- await_grant(binding),
         {:ok, port} <-
           Sipper.listen(pid, self(), binding: binding, peers: peers, routing: :loose_proxy) do
      {:ok, binding, port}
    else
      _ -> :error
    end
  end

  defp await_grant(binding) do
    receive do
      {:sipper_registration, ^binding, {:registered, _}} -> :ok
      {:sipper_registration, ^binding, _} -> :error
    after
      8000 -> :error
    end
  end

  def settings(%{domain: @domain, peers: [peer | _]} = config, credential) do
    account = [
      aor: "sip:#{credential.username}@#{@domain}",
      registrar: @service,
      outbound_proxy: @service,
      dialog_routing: :pinned_proxy,
      transport: :tls,
      profile: :tls_legacy_digest,
      next_hop: peer,
      credentials: [credential, %{credential | scope: :proxy}]
    ]

    account =
      case config do
        %{service: %{outbound_number: number}} -> Keyword.put(account, :calling_number, number)
        _ -> account
      end

    advertised = Map.get(config, :advertised, {to_string(:inet.ntoa(config.ip)), config.port})
    [admin: self(), account: account, ip: config.ip, advertised: advertised]
  end
end
