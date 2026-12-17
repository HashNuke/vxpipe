defmodule Vxpipe.Gateway.Telephony.SIP.Asterisk.Profile do
  @moduledoc "Dial extensions only through the specified private SIP registration."
  @behaviour Vxpipe.CallEngine.Telephony.Adapter
  alias Vxpipe.CallEngine.Telephony.AsteriskAccount
  alias Vxpipe.Gateway.Telephony.ConfiguredServiceProfile
  alias Vxpipe.Gateway.Telephony.SIP.{Adapter, Trunk}

  def new(options) do
    {:tenant, tenant} = Keyword.fetch!(options, :scope)
    id = Keyword.fetch!(options, :provider_connection_id)

    with true <- AsteriskAccount.matches?(options[:id], id),
         true <- is_nil(options[:outbound_number]) do
      {:ok,
       %ConfiguredServiceProfile{
         provider: :asterisk,
         provider_connection_id: id,
         adapter: __MODULE__,
         adapter_options: [
           tenant: tenant,
           service: options[:id],
           trunk: id,
           from: id,
           sip_credential_id: id,
           peer_key: options[:ingress_key]
         ],
         verifier_options: []
       }}
    else
      _ -> {:error, :invalid_sip_account}
    end
  end

  @impl true
  def dial(options, dial) do
    if dial.from == options[:trunk] and dial.answering_machine_detection == :disabled and
         AsteriskAccount.extension?(dial.to) do
      Trunk.dial(options, dial)
    else
      {:error, :caller_id_rejected}
    end
  end

  @impl true
  defdelegate answer(options, request), to: Adapter
  @impl true
  defdelegate end_leg(options, request), to: Adapter
  defdelegate input_format(), to: Adapter
  defdelegate media_pipelines(), to: Adapter
end
