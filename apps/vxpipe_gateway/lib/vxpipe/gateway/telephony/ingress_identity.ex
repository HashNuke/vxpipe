defmodule Vxpipe.Gateway.Telephony.IngressIdentity do
  @moduledoc "Safe configured-service identity passed to telephony ingress handlers."

  @enforce_keys [:service_id, :ingress_key, :scope, :provider, :provider_connection_id]
  defstruct @enforce_keys ++ [service_reference: nil, connection_type: nil]

  @type scope :: {:tenant, String.t()}

  @type t :: %__MODULE__{
          service_id: String.t(),
          ingress_key: String.t(),
          scope: scope(),
          provider: :telnyx | :twilio | :asterisk,
          provider_connection_id: String.t(),
          connection_type: atom(),
          service_reference: Vxpipe.CallEngine.Telephony.ServiceReference.t() | nil
        }

  def leg_key(%__MODULE__{} = identity, provider_leg_id) do
    case identity.service_reference do
      %{service_id: id, connection_type: type}
      when type not in [nil, "call_control", "media_streams"] ->
        {identity.scope, id, identity.provider, type, provider_leg_id}

      _ ->
        {identity.scope, identity.service_reference, identity.provider, provider_leg_id}
    end
  end

  def ingress_key(%__MODULE__{} = identity, provider_leg_id) do
    {:ingress, identity.provider, identity.ingress_key, identity.provider_connection_id,
     provider_leg_id}
  end

  def via(service, event) do
    {:via, Registry,
     {Vxpipe.Gateway.Telephony.LegRegistry, key(service.identity, event), {:incoming, service}}}
  end

  def key(identity, event),
    do: leg_key(identity, event.remote_attempt_id || event.provider_call_leg_id)
end
