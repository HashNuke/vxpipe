defmodule Vxpipe.Calls.TelephonyAdmissions do
  @moduledoc "Provider-neutral incoming telephony admission workflows."

  alias Vxpipe.CallEngine.Telephony.{AsteriskAccount, CallerIdentity, Event}

  alias Vxpipe.Calls.{
    FlowCredentials,
    Flows,
    PreparedCallFactory,
    Repositories,
    TelephonyAdmissionClaim
  }

  @spec claim_incoming(
          {:tenant, String.t()},
          String.t(),
          Event.t(),
          keyword()
        ) ::
          {:ok, TelephonyAdmissionClaim.t()}
          | {:duplicate, TelephonyAdmissionClaim.t()}
          | {:error, term()}
  def claim_incoming(scope, service, %Event{kind: :incoming} = event, options)
      when is_binary(service) and is_list(options) do
    with :ok <- incoming_event(event),
         key = route_key(event.provider, event.provider_connection_id, event.to),
         {:ok, event} <- normalize_destination(service, event),
         {:ok, route} <- Flows.resolve_telephony_route(scope, service, key, options),
         {:ok, revision} <-
           Flows.fetch(
             route.tenant_key,
             route.flow_id,
             route.flow_revision,
             options
           ),
         {:ok, call} <- PreparedCallFactory.build(revision, %{}, :telephony, options),
         :ok <- entry_caller(route.participant_ref, call.entry_caller),
         :ok <-
           Vxpipe.Calls.ProbePolicy.validate(
             Keyword.get(options, :probe_actor),
             event.provider_connection_id,
             call,
             options
           ),
         {:ok, participant} <- Map.fetch(call.plan.participants, route.participant_ref),
         {:ok, repository} <- Repositories.fetch(options, :call_repository) do
      claim = %TelephonyAdmissionClaim{
        call: %{
          call
          | state: :admitting,
            incoming_from: event.from,
            incoming_to: event.to,
            caller_id_number: CallerIdentity.phone_number(event.from),
            caller_id_name: CallerIdentity.display_name(event.caller_id_name),
            caller_sip_uri:
              CallerIdentity.sip_uri(event.from_sip_uri) || CallerIdentity.sip_uri(event.from)
        },
        participant_ref: route.participant_ref,
        participant_id: participant.participant_id,
        provider: event.provider,
        service: service,
        service_id: participant.telephony_service.service_id,
        connection_type: event.connection_type,
        remote_attempt_id: event.remote_attempt_id,
        provider_event_id: event.provider_event_id,
        provider_connection_id: event.provider_connection_id,
        provider_call_control_id: event.provider_call_control_id,
        provider_call_leg_id: event.provider_call_leg_id,
        provider_call_session_id: event.provider_call_session_id,
        accepted_at: now(options)
      }

      authorize = fn ->
        FlowCredentials.with_active(revision, call.plan, options, fn ->
          {:ok, :authorized}
        end)
      end

      if TelephonyAdmissionClaim.valid_service?(claim),
        do: Repositories.call(repository, :claim_incoming_telephony, [claim, authorize]),
        else: {:error, :telephony_service_mismatch}
    else
      :error -> {:error, :participant_not_found}
      {:error, _reason} = error -> error
    end
  end

  def claim_incoming(_scope, _service, %Event{}, _options),
    do: {:error, :invalid_incoming_telephony_event}

  @spec mark_started(TelephonyAdmissionClaim.t(), String.t(), DateTime.t(), keyword()) ::
          {:ok, TelephonyAdmissionClaim.t()} | {:error, term()}
  def mark_started(
        %TelephonyAdmissionClaim{} = claim,
        incarnation_id,
        %DateTime{} = started_at,
        options
      )
      when is_binary(incarnation_id) and byte_size(incarnation_id) > 0 and is_list(options) do
    with {:ok, repository} <- Repositories.fetch(options, :call_repository) do
      Repositories.call(repository, :mark_incoming_telephony_started, [
        claim,
        incarnation_id,
        started_at
      ])
    end
  end

  def mark_started(_claim, _incarnation_id, _started_at, _options),
    do: {:error, :invalid_telephony_call_start}

  @spec mark_failed(TelephonyAdmissionClaim.t(), atom(), keyword()) ::
          {:ok, TelephonyAdmissionClaim.t()} | {:error, term()}
  def mark_failed(%TelephonyAdmissionClaim{} = claim, reason, options)
      when reason in [:room_start_failed, :session_start_failed, :startup_unknown] and
             is_list(options) do
    with {:ok, repository} <- Repositories.fetch(options, :call_repository) do
      Repositories.call(repository, :mark_incoming_telephony_failed, [
        claim,
        reason,
        now(options)
      ])
    end
  end

  def mark_failed(_claim, _reason, _options), do: {:error, :invalid_telephony_call_failure}

  @doc false
  def route_key(:asterisk, authenticated_account, _reported_to), do: authenticated_account
  def route_key(_, _provider_connection, reported_to), do: reported_to

  # PBX routing is pinned to the authenticated registration. The SIP To address
  # and caller-supplied display strings never become routing or history fields.
  defp normalize_destination(service, %{provider: :asterisk} = event) do
    id = event.provider_connection_id

    if event.connection_type == "sip" and AsteriskAccount.matches?(service, id) do
      from =
        if AsteriskAccount.extension?(event.from),
          do: event.from,
          else: CallerIdentity.phone_number(event.from) || "anonymous"

      {:ok, %{event | from: from, to: id, caller_id_name: nil, from_sip_uri: nil}}
    else
      {:error, :telephony_service_mismatch}
    end
  end

  defp normalize_destination(_service, event), do: {:ok, event}

  defp incoming_event(%{connection_type: type} = event) when not is_nil(type) do
    if Event.valid?(event) and is_nil(event.provider_event_id) and
         is_nil(event.provider_call_leg_id) and
         optional_identifier?(event.provider_call_control_id) and
         optional_identifier?(event.provider_call_session_id),
       do: :ok,
       else: {:error, :invalid_incoming_telephony_event}
  end

  defp incoming_event(event) do
    required = [
      event.provider_event_id,
      event.provider_connection_id,
      event.provider_call_control_id,
      event.provider_call_leg_id,
      event.from,
      event.to
    ]

    if event.provider in [:telnyx, :twilio] and match?(%DateTime{}, event.occurred_at) and
         Enum.all?(required, &present?/1) and optional_identifier?(event.provider_call_session_id) do
      :ok
    else
      {:error, :invalid_incoming_telephony_event}
    end
  end

  defp optional_identifier?(nil), do: true
  defp optional_identifier?(value), do: present?(value)

  defp present?(value), do: is_binary(value) and byte_size(value) > 0

  defp entry_caller(participant_ref, participant_ref), do: :ok
  defp entry_caller(_participant_ref, _entry_caller), do: {:error, :participant_not_entry_caller}

  defp now(options), do: Keyword.get_lazy(options, :now, &DateTime.utc_now/0)
end
