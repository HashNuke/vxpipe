defmodule Vxpipe.CallEngine.KeypadPress do
  @moduledoc false

  alias Vxpipe.CallEngine.{Id, Flow.KeypadAction}
  alias Vxpipe.CallEngine.Archive.Recorder

  @enforce_keys [:key, :pressed_by, :event_id, :occurred_at, :source_participant_id]
  defstruct @enforce_keys ++ [:participant_id, :activation_id, :action]
  @type t :: %__MODULE__{}

  def new(command, pressed_by, active) do
    press = %__MODULE__{
      key: command.key,
      pressed_by: pressed_by,
      event_id: command.event_id,
      occurred_at: DateTime.utc_now(:millisecond),
      source_participant_id: command.participant_id
    }

    case active do
      {owner, activation, _} ->
        %{press | participant_id: owner.participant_id, activation_id: activation}

      nil ->
        press
    end
  end

  def trigger(press), do: Map.put(identity(press), "type", "dtmf")

  def record(press, outcome, state) do
    payload = Map.merge(identity(press), outcome_payload(outcome))

    payload =
      case press.action do
        %KeypadAction{} = action ->
          Map.put(
            payload,
            "action",
            Map.reject(Map.from_struct(action), fn {_, v} -> is_nil(v) end)
          )

        nil ->
          payload
      end

    recorder =
      Recorder.internal_fact(state.archive_recorder, :keypad_pressed,
        id: Id.generate(:event),
        occurred_at: press.occurred_at,
        participant_id: press.participant_id,
        activation_id: press.activation_id,
        source_participant_id: press.source_participant_id,
        payload: payload
      )

    %{state | archive_recorder: recorder}
  end

  defp identity(press),
    do: %{
      "key" => press.key,
      "pressed_by" => to_string(press.pressed_by),
      "event_id" => press.event_id
    }

  defp outcome_payload(:applied), do: %{"outcome" => "applied"}

  defp outcome_payload({status, reason}),
    do: %{"outcome" => to_string(status), "reason" => to_string(reason)}
end
