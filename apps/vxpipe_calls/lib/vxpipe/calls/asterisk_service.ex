defmodule Vxpipe.Calls.AsteriskService do
  @moduledoc "Exposes a tenant's PBX account as a phone service without carrying its password."

  alias Vxpipe.CallEngine.Telephony.AsteriskAccount

  alias Vxpipe.Calls.{
    ProviderCredential,
    ResolvedProviderCredential,
    ResolvedTelephonyService,
    TelephonyService
  }

  def snapshot(tenant, account) do
    service = service(tenant, account)

    identity = %ProviderCredential{
      id: service.id,
      version: account.credential_revision,
      tenant_key: tenant,
      provider: "asterisk",
      name: service.name,
      auth_kind: "sip"
    }

    %ResolvedTelephonyService{
      service: service,
      credential: %ResolvedProviderCredential{credential: identity, payload: %{}}
    }
  end

  def login(account),
    do: {account.server, account.port, account.username, account.auth || account.username}

  def service(tenant, account) do
    id = account.public_id
    peer = login(account)

    digest =
      :crypto.hash(:sha256, :erlang.term_to_binary(peer)) |> Base.url_encode64(padding: false)

    %TelephonyService{
      id: id,
      name: AsteriskAccount.service(id),
      tenant_key: tenant,
      ingress_key: "pbx_" <> digest,
      provider: "asterisk",
      connection_type: "sip",
      provider_connection_id: id,
      credential_id: id,
      sip_credential_id: id,
      answering_machine_detection: :disabled,
      media_token_ttl_ms: 60_000,
      webhook_tolerance_seconds: 300
    }
  end
end
