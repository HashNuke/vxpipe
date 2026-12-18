defmodule Vxpipe.Console.CallDirectoryPayload do
  @moduledoc "Payload-free public call rows shared by the directory and tenant dashboard."

  def call(call) do
    {direction, phone_number} = direction_phone(call)

    %{
      id: call.id,
      flow_id: call.flow_id,
      flow_name: call.flow_name,
      flow_revision: call.flow_revision,
      state: directory_state(call.state),
      direction: direction,
      phone_number: phone_number,
      created_at: DateTime.to_iso8601(call.created_at),
      duration_ms: duration(call)
    }
    |> sip_identity(call)
  end

  defp sip_identity(row, %{local_account_name: name, local_extension: extension})
       when is_binary(name) do
    Map.merge(row, %{local_account_name: name, local_extension: extension})
  end

  defp sip_identity(row, _), do: row

  defp duration(%{state: state, started_at: %DateTime{} = started, ended_at: %DateTime{} = ended})
       when state in [:ended, :failed], do: max(DateTime.diff(ended, started, :millisecond), 0)

  defp duration(_call), do: nil

  # CallDirectorySummary rows carry the projected direction/phone_number. Older
  # or hand-built rows without them fall back to unknown rather than guessing.
  defp direction_phone(%{direction: direction, phone_number: phone_number})
       when direction in [:incoming, :outgoing, :web, :unknown] and
              (is_binary(phone_number) or is_nil(phone_number)) do
    {Atom.to_string(direction), phone_number}
  end

  defp direction_phone(_call), do: {"unknown", nil}

  defp directory_state(state) when state in [:prepared, :admitting, :running], do: "ongoing"
  defp directory_state(state) when state in [:ended, :failed], do: "ended"
end
