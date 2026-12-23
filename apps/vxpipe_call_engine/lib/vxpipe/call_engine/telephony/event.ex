defmodule Vxpipe.CallEngine.Telephony.Event do
  @moduledoc "A provider-neutral, authenticated phone-leg lifecycle or media observation."

  alias Vxpipe.CallEngine.Telephony.MediaPacket

  @kinds [
    :incoming,
    :outgoing,
    :answered,
    :bridged,
    :recovery_playback_ended,
    :media_started,
    :media,
    :dtmf,
    :answering_machine,
    :ended
  ]
  @answering_machine_results [:human, :machine, :unknown]
  @end_reasons [:hangup, :busy, :no_answer, :failed, :timeout]
  @dtmf ~r/\A[0-9*#A-D]\z/

  @derive {Inspect,
           only: [
             :kind,
             :provider,
             :provider_event_id,
             :provider_connection_id,
             :provider_call_control_id,
             :provider_call_leg_id,
             :provider_call_session_id,
             :leg_id,
             :occurred_at,
             :occurred_at_provenance,
             :stream_id,
             :sequence_number,
             :answering_machine,
             :end_reason
           ]}
  @enforce_keys [:kind, :provider, :provider_call_control_id]
  defstruct @enforce_keys ++
              [
                connection_type: nil,
                remote_attempt_id: nil,
                provider_event_id: nil,
                provider_connection_id: nil,
                provider_call_leg_id: nil,
                provider_call_session_id: nil,
                leg_id: nil,
                playback_id: nil,
                playback_outcome: nil,
                occurred_at: nil,
                occurred_at_provenance: nil,
                stream_id: nil,
                sequence_number: nil,
                from: nil,
                to: nil,
                from_sip_uri: nil,
                caller_id_name: nil,
                digit: nil,
                briefing_receipt: nil,
                answering_machine: nil,
                end_reason: nil,
                callee_declined?: false,
                connection_failed?: false,
                media: nil
              ]

  @type kind ::
          :incoming
          | :outgoing
          | :answered
          | :bridged
          | :recovery_playback_ended
          | :media_started
          | :media
          | :dtmf
          | :answering_machine
          | :ended

  @type end_reason :: :hangup | :busy | :no_answer | :failed | :timeout

  @type t :: %__MODULE__{
          kind: kind(),
          provider: atom(),
          connection_type: String.t() | nil,
          remote_attempt_id: String.t() | nil,
          provider_event_id: nil | String.t(),
          provider_connection_id: nil | String.t(),
          provider_call_control_id: String.t() | nil,
          connection_type: String.t() | nil,
          remote_attempt_id: String.t() | nil,
          provider_call_leg_id: nil | String.t(),
          provider_call_session_id: nil | String.t(),
          leg_id: nil | String.t(),
          playback_id: nil | String.t(),
          playback_outcome: nil | :completed | :failed | :unknown,
          occurred_at: nil | DateTime.t(),
          occurred_at_provenance: nil | :provider_reported | :locally_measured,
          stream_id: nil | String.t(),
          sequence_number: nil | non_neg_integer(),
          from: nil | String.t(),
          to: nil | String.t(),
          from_sip_uri: nil | String.t(),
          caller_id_name: nil | String.t(),
          digit: nil | String.t(),
          briefing_receipt: nil | reference(),
          answering_machine: nil | :human | :machine | :unknown,
          end_reason: nil | end_reason(),
          callee_declined?: boolean(),
          connection_failed?: boolean(),
          media: nil | MediaPacket.t()
        }

  @spec valid?(t()) :: boolean()
  def valid?(%__MODULE__{} = event) do
    event.kind in @kinds and is_atom(event.provider) and
      identified?(event) and valid_time_provenance?(event) and
      valid_kind?(event)
  end

  defp valid_time_provenance?(%{occurred_at: nil, occurred_at_provenance: nil}), do: true

  defp valid_time_provenance?(%{
         occurred_at: %DateTime{},
         occurred_at_provenance: provenance
       })
       when provenance in [nil, :provider_reported, :locally_measured],
       do: true

  defp valid_time_provenance?(%__MODULE__{}), do: false

  defp valid_kind?(%__MODULE__{kind: :incoming} = event),
    do:
      present?(event.from) and present?(event.to) and present?(event.provider_connection_id) and
        lifecycle_identified?(event)

  defp valid_kind?(%__MODULE__{kind: :outgoing} = event),
    do:
      present?(event.leg_id) and present?(event.from) and present?(event.to) and
        present?(event.provider_connection_id) and lifecycle_identified?(event)

  defp valid_kind?(%__MODULE__{kind: kind} = event) when kind in [:answered, :bridged],
    do: lifecycle_identified?(event)

  defp valid_kind?(%__MODULE__{kind: :recovery_playback_ended} = event),
    do:
      present?(event.playback_id) and event.playback_outcome in [:completed, :failed, :unknown] and
        lifecycle_identified?(event)

  defp valid_kind?(%__MODULE__{kind: :media_started} = event),
    do: present?(event.stream_id)

  defp valid_kind?(%__MODULE__{kind: :media, media: %MediaPacket{} = media} = event) do
    present?(event.stream_id) and MediaPacket.valid?(media) and
      event.sequence_number == media.sequence_number
  end

  defp valid_kind?(%__MODULE__{kind: :dtmf, digit: digit} = event),
    do: is_binary(digit) and Regex.match?(@dtmf, digit) and lifecycle_identified?(event)

  defp valid_kind?(%__MODULE__{kind: :answering_machine, answering_machine: result} = event),
    do: result in @answering_machine_results and lifecycle_identified?(event)

  defp valid_kind?(%__MODULE__{kind: :ended, end_reason: reason} = event),
    do: reason in @end_reasons and lifecycle_identified?(event)

  defp valid_kind?(%__MODULE__{}), do: false

  defp identified?(%{connection_type: nil, remote_attempt_id: nil} = event),
    do: present?(event.provider_call_control_id)

  defp identified?(event),
    do: present?(event.connection_type) and present?(event.remote_attempt_id)

  defp lifecycle_identified?(%{remote_attempt_id: attempt} = event) when is_binary(attempt),
    do: match?(%DateTime{}, event.occurred_at)

  defp lifecycle_identified?(event) do
    present?(event.provider_event_id) and present?(event.provider_call_leg_id) and
      match?(%DateTime{}, event.occurred_at)
  end

  defp present?(value), do: is_binary(value) and value != ""
end
