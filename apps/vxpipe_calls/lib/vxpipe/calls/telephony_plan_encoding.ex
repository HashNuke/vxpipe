defmodule Vxpipe.Calls.TelephonyPlanEncoding do
  @moduledoc "Keeps stored plan bytes and their digests compatible during the connection type rollout."

  alias Vxpipe.CallEngine.Telephony.ServiceReference

  def encode(plan) do
    plan |> map_references(&wire_reference/1) |> :erlang.term_to_binary([:deterministic])
  end

  def upgrade(plan), do: map_references(plan, &upgrade_reference/1)

  # Historical digest migrations encode a partial plan with no participant bindings.
  defp map_references(%{participants: nil} = plan, _operation), do: plan

  defp map_references(plan, operation) do
    participants =
      Map.new(plan.participants, fn
        {id, %{telephony_service: %ServiceReference{} = reference} = participant} ->
          {id, %{participant | telephony_service: operation.(reference)}}

        entry ->
          entry
      end)

    %{plan | participants: participants}
  end

  defp wire_reference(%{connection_type: nil, configuration_revision: nil} = reference),
    do: Map.drop(reference, [:connection_type, :configuration_revision])

  defp wire_reference(reference), do: reference

  # Other missing or extra fields remain invalid under the codec's exact shape check.
  defp upgrade_reference(reference)
       when not is_map_key(reference, :connection_type) and
              not is_map_key(reference, :configuration_revision),
       do: Map.merge(reference, %{connection_type: nil, configuration_revision: nil})

  defp upgrade_reference(reference), do: reference
end
