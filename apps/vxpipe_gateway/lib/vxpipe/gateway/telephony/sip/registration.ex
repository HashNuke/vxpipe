defmodule Vxpipe.Gateway.Telephony.SIP.Registration do
  @moduledoc false
  @behaviour Sipper.CredentialResolver
  alias Vxpipe.Calls.SIPCredentials
  alias Vxpipe.Gateway.Telephony.LegRegistry
  alias Vxpipe.Gateway.Telephony.SIP.Asterisk.Login

  @domain "sip.telnyx.eu"

  def credential(tenant, name, id, options, domain \\ @domain)
      when domain in ["sip.telnyx.eu", "sip.telnyx.com"] do
    Registry.unregister(LegRegistry, {__MODULE__, id})

    with {:ok, %SIPCredentials{username: username}} <-
           SIPCredentials.fetch(tenant, name, id, options),
         {:ok, _} <-
           Registry.register(LegRegistry, {__MODULE__, id}, {tenant, name, username, options}) do
      Sipper.Credential.new(
        scope: :origin,
        service: "sip:" <> domain,
        realm: domain,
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
    [
      expires: 600,
      refresh: {:percent, 90},
      keepalive: {:crlf, 180},
      contact_profile: :explicit_tls_transport
    ]
  end

  # Asterisk accepts TLS registration without RFC 5626 CRLF ping/pong.
  # Refresh the registration on the connection before its lease expires.
  def options(provider) do
    if require_pong?(provider),
      do: options(),
      else: [expires: 120, refresh: {:percent, 50}, contact_profile: :explicit_tls_transport]
  end

  @doc false
  def require_pong?(:asterisk), do: false
  def require_pong?(_), do: true

  def listen(pid, peers, provider, timeout \\ 8000) do
    with {:ok, binding} <- Sipper.register(pid, options(provider)),
         :ok <- await_grant(binding, timeout),
         {:ok, port} <-
           Sipper.listen(pid, self(), binding: binding, peers: peers, routing: :loose_proxy) do
      {:ok, binding, port}
    else
      {:error, :rejected} -> {:error, :rejected}
      {:error, :network} when provider == :telnyx -> {:error, :network}
      _ -> {:error, :unreachable}
    end
  end

  defp await_grant(binding, timeout) do
    receive do
      {:sipper_registration, ^binding, {:registered, _}} ->
        :ok

      {:sipper_registration, ^binding, {:ended, {_, %Sipper.Error{} = error}}} ->
        {:error, failure(error)}

      {:sipper_registration, ^binding, _} ->
        :error
    after
      timeout -> {:error, :network}
    end
  end

  def failure(%Sipper.Error{kind: kind})
      when kind in [:auth_rejected, :auth_exhausted, :auth_scope],
      do: :rejected

  def failure(%Sipper.Error{status: status}) when status in [401, 403, 407], do: :rejected
  def failure(%Sipper.Error{status: 503}), do: :network
  def failure(%Sipper.Error{kind: kind}) when kind in [:transport, :timer_f], do: :network
  def failure(_), do: :unreachable

  def retry?(:rejected), do: false
  def retry?(:unreachable), do: true

  def retry(status, delay) do
    if retry?(status), do: div(delay, 2) + :rand.uniform(div(delay, 2)), else: :park
  end

  def unregister(binding) do
    with :ok <- Sipper.unregister(binding) do
      receive do
        {:sipper_registration, ^binding, {:ended, _}} -> :ok
      after
        1500 -> :unconfirmed
      end
    end
  end

  def settings(%{provider: :asterisk} = config, credential),
    do: Login.settings(config, credential)

  def settings(%{domain: domain, peers: [peer | _]} = config, credential)
      when domain in ["sip.telnyx.eu", "sip.telnyx.com"] do
    account = [
      aor: "sip:#{credential.username}@#{domain}",
      registrar: "sip:" <> domain,
      outbound_proxy: "sip:" <> domain,
      dialog_routing: :pinned_proxy,
      transport: :tls,
      profile: :digest_md5_tls,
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

  # The TLS proxy name and next hop remain fixed independently of the
  # Request-URI. Never infer an Asterisk destination from a received header.
  def target(config, number) do
    case invite_origin(Map.get(config, :provider), Map.get(config, :peers), config.domain) do
      {:peer, peer} -> "sip:#{number}@#{Login.authority(peer)}"
      {:domain, domain} -> "sip:#{number}@#{domain}"
      :error -> :error
    end
  end

  @doc false
  def invite_origin(:asterisk, [peer], _), do: {:peer, peer}
  def invite_origin(:asterisk, _, _), do: :error
  def invite_origin(_, _, domain), do: {:domain, domain}
end
