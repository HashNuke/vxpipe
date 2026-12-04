defmodule Vxpipe.Console.CallDirectoryPayload do
  @moduledoc "Payload-free public call rows shared by the directory and tenant dashboard."

  def call(call) do
    %{
      id: call.id,
      flow_id: call.flow_id,
      flow_name: call.flow_name,
      flow_revision: call.flow_revision,
      state: directory_state(call.state),
      created_at: DateTime.to_iso8601(call.created_at),
      duration_ms: duration(call)
    }
  end

  defp duration(%{state: state, started_at: %DateTime{} = started, ended_at: %DateTime{} = ended})
       when state in [:ended, :failed], do: max(DateTime.diff(ended, started, :millisecond), 0)

  defp duration(_call), do: nil

  defp directory_state(state) when state in [:prepared, :admitting, :running], do: "ongoing"
  defp directory_state(state) when state in [:ended, :failed], do: "ended"
end
