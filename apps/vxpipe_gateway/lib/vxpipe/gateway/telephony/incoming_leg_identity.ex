defmodule Vxpipe.Gateway.Telephony.IncomingLegIdentity do
  @moduledoc "Private carrier identity and initial usage retained before admission binding."

  alias Vxpipe.CallEngine.Telephony.Event
  alias Vxpipe.Gateway.Telephony.{ConfiguredService, LegUsage, MediaBinding}

  @derive {Inspect, only: [:binding]}
  @enforce_keys [:binding, :service, :usage]
  defstruct @enforce_keys

  @type t :: %__MODULE__{
          binding: MediaBinding.t(),
          service: ConfiguredService.t(),
          usage: LegUsage.t() | nil
        }
  def start_time(%Event{occurred_at: %DateTime{} = occurred_at}, _clock), do: occurred_at
  def start_time(%Event{kind: :media_started}, clock), do: clock.()

  def matching_event(claim, event) do
    if event.provider == claim.provider and
         Vxpipe.Gateway.Telephony.ConnectionIdentity.same?(
           claim.connection_type,
           claim.remote_attempt_id,
           event.connection_type,
           event.remote_attempt_id
         ) and
         event.provider_connection_id == claim.provider_connection_id and
         event.provider_call_control_id == claim.provider_call_control_id and
         event.provider_call_leg_id == claim.provider_call_leg_id and
         event.provider_call_session_id == claim.provider_call_session_id,
       do: :ok,
       else: {:error, :telephony_leg_mismatch}
  end
end
