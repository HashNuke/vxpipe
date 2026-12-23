defmodule Vxpipe.Console.CallInspectionKeypad do
  @moduledoc false

  alias Vxpipe.Calls.CallTimeline

  @transfers [
    :participant_transfer_started,
    :participant_transfer_completed,
    :participant_transfer_failed
  ]

  def fields(%{kind: :keypad_pressed, payload: payload} = entry, context) do
    with %{"key" => key} = identity <- identity(payload, context),
         %{} = outcome <- outcome(payload, context) do
      keypad = Map.put(identity, "outcome", outcome)

      keypad =
        case context.plan.participants do
          %{"__entry__" => %{participant_id: id}} when id == entry.participant_id ->
            Map.put(keypad, "owner_name", "Entry")

          _ ->
            keypad
        end

      %{"text" => "Keypad press #{key}", "keypad" => keypad}
    else
      _ -> %{}
    end
  end

  def fields(%{kind: kind, payload: payload} = entry, context) when kind in @transfers do
    destination = payload["destination_participant_id"] || payload["destination_flow_key"]

    phase =
      case kind do
        :participant_transfer_failed -> failure_label(payload)
        :participant_transfer_started -> "started"
        :participant_transfer_completed -> "completed"
      end

    fields =
      if destination,
        do: %{"text" => "Transfer to #{name(destination, context)} · #{phase}"},
        else: %{}

    case trigger(payload["trigger"], entry, context) do
      nil -> fields
      trigger -> Map.put(fields, "trigger", trigger)
    end
  end

  def fields(_entry, _context), do: %{}

  defp trigger(%{"type" => "model", "tool_call_id" => id}, entry, context) when is_binary(id) do
    %{
      "type" => "model",
      "tool_call_id" => id,
      "conversation_item_id" => CallTimeline.tool_target(context.targets, id, entry)
    }
  end

  defp trigger(%{"type" => "dtmf"} = payload, _entry, context) do
    case identity(payload, context) do
      nil -> nil
      identity -> Map.put(identity, "type", "dtmf")
    end
  end

  defp trigger(%{"type" => "entry", "reason" => reason}, _, _)
       when reason in ["opening_completed", "key_wait_elapsed"],
       do: %{"type" => "entry", "reason" => reason}

  defp trigger(_, _, _), do: nil

  defp identity(%{"key" => key, "event_id" => event, "pressed_by" => presser}, context)
       when is_binary(key) and is_binary(event) and is_binary(presser) do
    %{
      "key" => key,
      "event_id" => event,
      "pressed_by" => if(presser == "caller", do: presser, else: runtime_id(presser, context))
    }
  end

  defp identity(_, _), do: nil

  defp outcome(%{"outcome" => "ignored", "reason" => reason}, _context)
       when reason in ~w(no_matching_action no_active_participant transfer_in_progress opening_playing),
       do: %{"status" => "ignored", "reason" => reason}

  defp outcome(%{"outcome" => "applied", "action" => action}, context),
    do: %{"status" => "applied", "action" => action_text(action, context)}

  defp outcome(%{"outcome" => "failed", "action" => action, "reason" => reason}, context)
       when is_binary(reason),
       do: %{
         "status" => "failed",
         "action" => action_text(action, context),
         "reason" => String.replace(reason, "_", " ")
       }

  defp outcome(_, _), do: nil

  defp action_text(%{"type" => "transfer", "participant" => key}, context) when is_binary(key),
    do: "Transfer to #{name(key, context)}"

  defp action_text(%{"type" => "variable", "section" => section, "path" => path}, _context)
       when is_binary(section) and is_list(path),
       do: "Set #{Enum.join([section | path], ".")} = true"

  defp action_text(_, _), do: "Keypad action"

  defp name(key, context), do: Map.get(context.names, runtime_id(key, context), key)

  defp runtime_id(key, context) do
    case Map.get(context.plan.participants, key) do
      nil -> key
      participant -> participant.participant_id
    end
  end

  defp failure_label(payload) do
    label =
      case payload["cause"] do
        "staff_busy" -> "busy"
        "staff_unanswered" -> "no answer"
        "staff_rejected" -> "declined"
        "staff_connection_failed" -> "connection failed"
        _ -> nil
      end

    entry = match?(%{"type" => "entry"}, payload["trigger"])
    if show_failure?(entry, not is_nil(label)), do: label, else: "failed"
  end

  @doc false
  def show_failure?(entry, known), do: entry and known
end
