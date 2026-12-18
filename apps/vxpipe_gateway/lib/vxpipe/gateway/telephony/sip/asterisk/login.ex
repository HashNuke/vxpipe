defmodule Vxpipe.Gateway.Telephony.SIP.Asterisk.Login do
  @moduledoc "Resolves a private login at signing time for the approved account revision."
  @behaviour Sipper.CredentialResolver
  alias Vxpipe.Calls.{AsteriskService, SIPAccounts}
  alias Vxpipe.Gateway.Telephony.LegRegistry

  defp identity(account) do
    account
    |> Map.take([:tenant_key, :id, :credential_revision])
    |> Map.put(:login, AsteriskService.login(account))
  end

  # A delayed challenge from a retired connection cannot resolve against
  # the credentials of a new registration under the same public account ID.
  def locator(account), do: "#{account.tenant_key}/#{account.id}/#{account.credential_revision}"

  def credential(account, peer, options) do
    locator = locator(account)
    key = {__MODULE__, locator}
    identity = identity(account)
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
         ^identity <- identity(current) do
      {:ok, current.password}
    else
      _ -> :error
    end
  end

  def authority({ip, port}), do: "#{:inet.ntoa(ip)}:#{port}"

  def settings(%{peers: [peer]} = config, credential) do
    service = "sip:" <> config.domain
    # Asterisk authenticates INVITE with an origin challenge. Sipper's
    # proxy-only mode would strip that credential. Scope it to the PBX's
    # numeric Contact so a signed dialog can acknowledge that exact peer.
    invite = %{credential | service: "sip:" <> authority(peer)}

    account = [
      aor: "sip:#{config.username}@#{config.domain}",
      registrar: service,
      outbound_proxy: service,
      transport: :tls,
      tls_source_port: :advertised,
      dialog_routing: :private_pbx,
      profile: :digest_md5_tls,
      tls: [trust: {:cacertfile, config.ca_file}],
      next_hop: peer,
      credentials: [credential, invite, %{credential | scope: :proxy}]
    ]

    port = source_port()
    advertised = {to_string(:inet.ntoa(config.ip)), port}
    [admin: self(), account: account, ip: config.ip, port: port, advertised: advertised]
  end

  # Request an unused port from the OS without opening a listening socket.
  # A bind race during handoff still follows the bounded network retry path.
  defp source_port do
    {:ok, socket} = :socket.open(:inet, :stream, :tcp)

    try do
      :ok = :socket.bind(socket, %{family: :inet, addr: :any, port: 0})
      {:ok, %{port: port}} = :socket.sockname(socket)
      port
    after
      :socket.close(socket)
    end
  end
end
