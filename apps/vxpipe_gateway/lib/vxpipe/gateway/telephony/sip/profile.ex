defmodule Vxpipe.Gateway.Telephony.SIP.Profile do
  @moduledoc false

  alias Vxpipe.Gateway.Telephony.ConfiguredServiceProfile
  alias Vxpipe.Gateway.Telephony.SIP.Adapter

  def new(options) do
    {:tenant, tenant} = Keyword.fetch!(options, :scope)
    trunk = Keyword.fetch!(options, :provider_connection_id)

    with :ok <- Vxpipe.Calls.TelephonyService.identifier(trunk) do
      {:ok,
       %ConfiguredServiceProfile{
         provider: :telnyx,
         provider_connection_id: trunk,
         adapter: Adapter,
         adapter_options: [
           tenant: tenant,
           trunk: trunk,
           service: options[:id],
           from: options[:outbound_number]
         ],
         verifier_options: []
       }}
    end
  end
end
