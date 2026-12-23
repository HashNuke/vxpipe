defmodule Vxpipe.CallEngine.Telephony.OutboundLegRequest do
  @moduledoc "Exact room destination authorized for one provider-neutral outbound phone leg."

  alias Vxpipe.CallEngine.Telephony.{AsteriskAccount, ServiceReference}

  @phone_number ~r/\A\+[1-9][0-9]{1,14}\z/

  @derive {Inspect,
           only: [
             :tenant_id,
             :actor_id,
             :call_id,
             :room_id,
             :incarnation_id,
             :participant_id,
             :service_id
           ]}
  @enforce_keys [
    :tenant_id,
    :actor_id,
    :call_id,
    :room_id,
    :incarnation_id,
    :participant_id,
    :service_id,
    :from,
    :to
  ]
  defstruct @enforce_keys ++
              [
                dtmf_source: :media_stream,
                service_reference: nil,
                purpose: :transfer,
                entry_attempt: nil,
                ring_timeout_ms: nil,
                room_owner: nil,
                attempt_id: nil
              ]

  @type t :: %__MODULE__{
          tenant_id: String.t(),
          actor_id: String.t(),
          call_id: String.t(),
          room_id: String.t(),
          incarnation_id: String.t(),
          participant_id: String.t(),
          service_id: String.t(),
          service_reference: Vxpipe.CallEngine.Telephony.ServiceReference.t() | nil,
          dtmf_source: :media_stream,
          purpose: :initial | :transfer,
          entry_attempt: reference() | nil,
          ring_timeout_ms: pos_integer() | nil,
          room_owner: pid() | nil,
          attempt_id: reference() | nil,
          from: String.t(),
          to: String.t()
        }

  @spec valid?(t()) :: boolean()
  def valid?(%__MODULE__{} = request) do
    Enum.all?(
      [
        request.tenant_id,
        request.actor_id,
        request.call_id,
        request.room_id,
        request.incarnation_id,
        request.participant_id,
        request.service_id
      ],
      &present?/1
    ) and valid_addresses?(request) and valid_purpose?(request)
  end

  defp valid_addresses?(%{
         purpose: :transfer,
         tenant_id: tenant,
         service_id: name,
         service_reference: %ServiceReference{
           provider: "asterisk",
           connection_type: "sip",
           tenant_id: tenant,
           name: name,
           service_id: id,
           credential_id: id,
           provider_connection_id: id
         },
         from: id,
         to: extension
       }) do
    AsteriskAccount.matches?(name, id) and AsteriskAccount.extension?(extension)
  end

  defp valid_addresses?(%{service_reference: %{provider: "asterisk"}}), do: false

  defp valid_addresses?(request),
    do:
      is_nil(AsteriskAccount.id(request.service_id)) and phone_number?(request.from) and
        phone_number?(request.to)

  defp valid_purpose?(%{purpose: :transfer, ring_timeout_ms: ms}),
    do: is_nil(ms) or (is_integer(ms) and ms in 5000..60000 and rem(ms, 1000) == 0)

  defp valid_purpose?(%{
         purpose: :initial,
         ring_timeout_ms: nil,
         room_owner: owner,
         attempt_id: attempt
       }),
       do: is_pid(owner) and is_reference(attempt)

  defp valid_purpose?(_request), do: false

  defp phone_number?(value), do: is_binary(value) and Regex.match?(@phone_number, value)
  defp present?(value), do: is_binary(value) and value != ""
end
