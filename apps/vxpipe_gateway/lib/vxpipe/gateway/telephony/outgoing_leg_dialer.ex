defmodule Vxpipe.Gateway.Telephony.OutgoingLegDialer do
  @moduledoc false

  alias Vxpipe.CallEngine.Telephony.{Dial, OutboundLegRequest}

  alias Vxpipe.Gateway.Telephony.{
    ConfiguredService,
    LegUsage,
    ProviderEndpoint
  }

  @spec identify(String.t(), OutboundLegRequest.t(), ConfiguredService.t(), keyword()) ::
          {:ok, LegUsage.t() | nil} | {:error, term()}
  def identify(leg_id, request, service, usage_options) when is_list(usage_options) do
    with :ok <- validate(leg_id, request, service) do
      {:ok, LegUsage.start_outgoing(request, service, leg_id, usage_options)}
    end
  end

  @spec prepare(
          String.t(),
          OutboundLegRequest.t(),
          ConfiguredService.t(),
          GenServer.server(),
          pid(),
          LegUsage.t() | nil
        ) :: {:ok, Dial.t(), LegUsage.t() | nil} | {:error, term(), LegUsage.t() | nil}
  def prepare(leg_id, request, service, media_admission, leg, usage)
      when is_binary(leg_id) and is_pid(leg) do
    dial = dial_request(leg_id, request, service)

    case ProviderEndpoint.prepare_dial(service, dial, media_admission, leg) do
      {:ok, prepared} -> {:ok, prepared, usage}
      {:error, reason} -> {:error, reason, usage}
    end
  end

  defp validate(leg_id, %OutboundLegRequest{} = request, %ConfiguredService{} = service) do
    identity = service.identity

    if valid_leg_id?(leg_id) and OutboundLegRequest.valid?(request) and
         permitted?(identity, request) and
         (request.purpose == :initial or :transfer in service.capabilities) and
         identity.service_id == request.service_id and
         matching_scope?(identity.scope, request.tenant_id) do
      :ok
    else
      {:error, :invalid_outbound_telephony_request}
    end
  end

  defp permitted?(identity, %{service_reference: %{provider: "asterisk"} = reference} = request) do
    supported?(identity.provider, request.purpose, true) and
      identity.service_reference == reference
  end

  defp permitted?(identity, request), do: supported?(identity.provider, request.purpose, false)

  @doc false
  def supported?(:asterisk, :transfer, true), do: true
  def supported?(provider, _, false), do: provider in [:telnyx, :twilio]
  def supported?(_, _, _), do: false

  defp matching_scope?({:tenant, tenant_id}, tenant_id), do: true
  defp matching_scope?(_scope, _tenant_id), do: false

  defp valid_leg_id?(leg_id),
    do: is_binary(leg_id) and byte_size(leg_id) > 0 and byte_size(leg_id) <= 128

  defp dial_request(leg_id, request, service) do
    %Dial{
      leg_id: leg_id,
      from: request.from,
      to: request.to,
      answering_machine_detection: service.answering_machine_detection
    }
  end
end
