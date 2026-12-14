defmodule Vxpipe.Gateway.Telephony.ProviderEndpoint do
  @moduledoc false

  alias Vxpipe.Gateway.Telephony.{ConfiguredService, MediaAdmission}
  alias Vxpipe.Providers.Telnyx.PublicEndpoint, as: TelnyxEndpoint
  alias Vxpipe.Providers.Twilio.PublicEndpoint, as: TwilioEndpoint

  def prepare_answer(%{transport: :direct}, _binding, _admission), do: {:ok, nil}

  def prepare_answer(service, binding, admission) do
    with {:ok, token} <-
           MediaAdmission.issue(admission, binding, service.media_token_ttl_ms, service) do
      {:ok, media_url(service, token)}
    end
  end

  def prepare_dial(%{transport: :direct}, dial, _admission, _leg), do: {:ok, dial}

  def prepare_dial(service, dial, admission, leg) do
    with {:ok, token} <- reserve(admission, service, leg) do
      {:ok,
       %{
         dial
         | callback_url: event_url(service, dial.leg_id),
           media_url: media_url(service, token)
       }}
    end
  end

  defp reserve(media_admission, service, leg) do
    MediaAdmission.reserve(
      media_admission,
      service.identity.ingress_key,
      leg,
      service.media_token_ttl_ms,
      service
    )
  catch
    :exit, _reason -> {:error, :media_admission_unavailable}
  end

  @spec event_url(ConfiguredService.t(), String.t()) :: String.t()
  def event_url(%ConfiguredService{identity: %{provider: :telnyx}} = service, _leg_id) do
    TelnyxEndpoint.event_url(service)
  end

  def event_url(%ConfiguredService{identity: %{provider: :twilio}} = service, leg_id) do
    TwilioEndpoint.event_url(service, leg_id)
  end

  @spec media_url(ConfiguredService.t(), String.t()) :: String.t()
  def media_url(%ConfiguredService{identity: %{provider: :telnyx}} = service, token) do
    TelnyxEndpoint.media_url(service, token)
  end

  def media_url(%ConfiguredService{identity: %{provider: :twilio}} = service, token) do
    TwilioEndpoint.media_url(service, token)
  end
end
