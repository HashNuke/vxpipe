defmodule Vxpipe.Gateway.Telephony.MediaBinding do
  @moduledoc "An exact live telephony leg and its authorized media transport."

  @derive {Inspect,
           only: [
             :provider,
             :service_id,
             :tenant_id,
             :call_id,
             :room_id,
             :incarnation_id,
             :participant_id,
             :provider_call_leg_id
           ]}
  @enforce_keys [
    :provider,
    :service_id,
    :ingress_key,
    :tenant_id,
    :call_id,
    :room_id,
    :incarnation_id,
    :participant_id,
    :provider_connection_id,
    :provider_call_control_id,
    :provider_call_leg_id,
    :provider_call_session_id,
    :client_state_leg_id,
    :leg
  ]
  defstruct @enforce_keys ++
              [
                entry_attempt: nil,
                direct_profile: nil,
                remote_attempt_id: nil,
                connection_type: nil,
                cleanup_binding: nil,
                caller_recovery?: false,
                from: nil,
                to: nil
              ]

  @type t :: %__MODULE__{
          provider: atom(),
          entry_attempt: reference() | nil,
          direct_profile: module() | nil,
          remote_attempt_id: String.t() | nil,
          connection_type: String.t() | nil,
          service_id: String.t(),
          ingress_key: String.t(),
          tenant_id: String.t(),
          call_id: String.t(),
          room_id: String.t(),
          incarnation_id: String.t(),
          participant_id: String.t(),
          provider_connection_id: String.t(),
          provider_call_control_id: String.t() | nil,
          provider_call_leg_id: String.t() | nil,
          provider_call_session_id: nil | String.t(),
          client_state_leg_id: String.t(),
          leg: pid(),
          caller_recovery?: boolean(),
          from: nil | String.t(),
          to: nil | String.t(),
          cleanup_binding: map() | nil
        }

  @spec valid?(t()) :: boolean()
  def valid?(%__MODULE__{} = binding) do
    valid_provider?(binding) and is_pid(binding.leg) and
      Enum.all?(
        [
          binding.service_id,
          binding.ingress_key,
          binding.tenant_id,
          binding.call_id,
          binding.room_id,
          binding.incarnation_id,
          binding.participant_id,
          binding.provider_connection_id,
          binding.client_state_leg_id
        ],
        &present?/1
      ) and valid_transport?(binding) and optional_identifier?(binding.provider_call_session_id) and
      match?({:ok, _}, cleanup_binding(binding))
  end

  defp valid_provider?(%{
         provider: :asterisk,
         connection_type: "sip",
         direct_profile: Vxpipe.Gateway.Telephony.SIP.Asterisk.Profile
       }),
       do: true

  defp valid_provider?(binding), do: binding.provider in [:telnyx, :twilio]

  defp valid_transport?(%{direct_profile: nil} = binding),
    do:
      is_nil(binding.remote_attempt_id) and is_nil(binding.connection_type) and
        present?(binding.provider_call_control_id) and present?(binding.provider_call_leg_id)

  defp valid_transport?(binding),
    do: present?(binding.remote_attempt_id) and present?(binding.connection_type)

  @doc false
  def cleanup_binding(%__MODULE__{cleanup_binding: nil}), do: {:ok, nil}

  def cleanup_binding(%__MODULE__{
        tenant_id: tenant,
        call_id: call,
        room_id: room,
        incarnation_id: incarnation,
        cleanup_binding:
          %{tenant_key: tenant, call_id: call, room_id: room, incarnation_id: incarnation} =
            binding
      })
      when map_size(binding) == 4 and is_binary(call) and byte_size(call) in 1..128,
      do: {:ok, binding}

  def cleanup_binding(%__MODULE__{}), do: {:error, :invalid_cleanup_binding}

  @spec matches_event?(t(), Vxpipe.CallEngine.Telephony.Event.t()) :: boolean()
  def matches_event?(%__MODULE__{} = binding, %Vxpipe.CallEngine.Telephony.Event{} = event) do
    Vxpipe.CallEngine.Telephony.Event.valid?(event) and event.provider == binding.provider and
      Vxpipe.Gateway.Telephony.ConnectionIdentity.same?(
        binding.connection_type,
        binding.remote_attempt_id,
        event.connection_type,
        event.remote_attempt_id
      ) and
      event.provider_connection_id == binding.provider_connection_id and
      event.provider_call_control_id == binding.provider_call_control_id and
      event.provider_call_leg_id == binding.provider_call_leg_id and
      event.provider_call_session_id == binding.provider_call_session_id and
      address_matches?(binding.from, event.from) and address_matches?(binding.to, event.to)
  end

  defp address_matches?(nil, _event), do: true
  defp address_matches?(_binding, nil), do: true
  defp address_matches?(binding, event), do: binding == event

  defp present?(value), do: is_binary(value) and value != ""
  defp optional_identifier?(nil), do: true
  defp optional_identifier?(value), do: present?(value)
end
