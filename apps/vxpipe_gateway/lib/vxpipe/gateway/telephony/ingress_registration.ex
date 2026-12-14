defmodule Vxpipe.Gateway.Telephony.IngressRegistration do
  @moduledoc false

  alias Vxpipe.Gateway.Telephony.IngressIdentity

  @registry Vxpipe.Gateway.Telephony.LegRegistry

  def register(service, provider_leg, kind) do
    keys =
      case service.identity do
        _ when service.transport == :direct ->
          []

        %{
          provider: :telnyx,
          service_reference: %{credential_name: "telnyx"}
        } ->
          [{:scoped_telnyx, service.identity.provider_connection_id, provider_leg}]

        %{provider: :twilio} ->
          [IngressIdentity.ingress_key(service.identity, provider_leg)]
      end

    Enum.reduce_while(keys, {:ok, []}, fn key, {:ok, registered} ->
      case Registry.register(@registry, key, {kind, service}) do
        {:ok, _owner} ->
          {:cont, {:ok, [key | registered]}}

        {:error, _reason} ->
          Enum.each(registered, &Registry.unregister(@registry, &1))
          {:halt, {:error, :telephony_leg_already_owned}}
      end
    end)
  end
end
