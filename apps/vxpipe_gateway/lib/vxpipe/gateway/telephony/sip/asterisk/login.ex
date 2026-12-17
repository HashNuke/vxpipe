defmodule Vxpipe.Gateway.Telephony.SIP.Asterisk.Login do
  @moduledoc "Resolves a private login at signing time for the approved account revision."
  @behaviour Sipper.CredentialResolver
  alias Vxpipe.Calls.SIPAccounts
  alias Vxpipe.Gateway.Telephony.LegRegistry

  @identity [:tenant_key, :id, :version, :server, :port, :username, :auth]

  # A delayed challenge from a retired connection cannot resolve against
  # the credentials of a new registration under the same public account ID.
  def locator(account), do: "#{account.tenant_key}/#{account.id}/#{account.version}"

  def credential(account, peer, options) do
    locator = locator(account)
    key = {__MODULE__, locator}
    identity = Map.take(account, @identity)
    Registry.unregister(LegRegistry, key)

    with true <- peer.domain == account.server,
         [{_, port}] when port == account.port <- peer.peers,
         {:ok, _} <- Registry.register(LegRegistry, key, {identity, options}) do
      Sipper.Credential.new(
        scope: :origin,
        service: "sip:" <> peer.domain,
        realm: peer.realm,
        username: account.auth || account.username,
        source: {:resolver, __MODULE__, locator}
      )
    else
      _ -> {:error, :sip_credentials_unavailable}
    end
  end

  @impl true
  def fetch_password(locator) do
    with [{_, {identity, options}}] <- Registry.lookup(LegRegistry, {__MODULE__, locator}),
         {:ok, %SIPAccounts{} = current} <-
           SIPAccounts.resolve(identity.tenant_key, identity.id, options),
         ^identity <- Map.take(current, @identity) do
      {:ok, current.password}
    else
      _ -> :error
    end
  end

  def settings(%{peers: [peer]} = config, credential) do
    service = "sip:" <> config.domain

    account = [
      aor: "sip:#{config.username}@#{config.domain}",
      registrar: service,
      outbound_proxy: service,
      dialog_routing: :pinned_proxy,
      transport: :tls,
      profile: :tls_legacy_digest,
      tls: [trust: {:cacertfile, config.ca_file}],
      next_hop: peer,
      credentials: [credential, %{credential | scope: :proxy}]
    ]

    port = 49_151 + :rand.uniform(16_384)
    advertised = {to_string(:inet.ntoa(config.ip)), port}
    [admin: self(), account: account, ip: config.ip, port: port, advertised: advertised]
  end
end
