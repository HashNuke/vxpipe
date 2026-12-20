defmodule Vxpipe.Calls.TelephonyPlanEncoding do
  @moduledoc "Keeps stored plan bytes and their digests compatible as new fields are introduced."

  alias Vxpipe.CallEngine.Flow.{ConnectionIntent, DataRequest}
  alias Vxpipe.CallEngine.Telephony.ServiceReference

  def encode(plan) do
    plan
    |> map_references(&wire_reference/1)
    |> map_requests(&wire_settings/1)
    |> omit_empty_requests()
    |> omit_ordinary_call()
    |> :erlang.term_to_binary([:deterministic])
  end

  def upgrade(plan),
    do:
      plan
      |> map_references(&upgrade_reference/1)
      |> Map.put_new(:data_requests, %{})
      |> map_requests(&Map.put_new(&1, :retry_mode, :agent))
      |> Map.put_new(:diagnostic, false)

  defp omit_ordinary_call(%{diagnostic: false} = plan), do: Map.delete(plan, :diagnostic)
  defp omit_ordinary_call(plan), do: plan

  defp omit_empty_requests(%{data_requests: requests} = plan) when requests == %{},
    do: Map.delete(plan, :data_requests)

  defp omit_empty_requests(plan), do: plan

  # Older bindings stored no retry mode. Preserve their original bytes for
  # claim replay, and restore only that missing field before shape validation.
  defp map_requests(%{data_requests: requests} = plan, operation) when is_map(requests) do
    bindings =
      Map.new(requests, fn
        {key, %{settings: %DataRequest{} = settings} = binding} ->
          {key, %{binding | settings: operation.(settings)}}

        entry ->
          entry
      end)

    %{plan | data_requests: bindings}
  end

  defp map_requests(plan, _), do: plan

  defp wire_settings(settings) do
    if legacy_retry?(settings), do: Map.delete(settings, :retry_mode), else: settings
  end

  @doc false
  def legacy_retry?(%{retry_mode: :agent}), do: true
  def legacy_retry?(_), do: false

  # Historical digest migrations encode a partial plan with no participant bindings.
  defp map_references(%{participants: nil} = plan, _operation), do: plan

  defp map_references(plan, operation) do
    participants =
      Map.new(plan.participants, fn {id, participant} ->
        {id,
         participant |> convert(:connection, operation) |> convert(:telephony_service, operation)}
      end)

    %{plan | participants: participants}
  end

  defp convert(participant, key, operation) do
    case Map.fetch(participant, key) do
      {:ok, value} -> Map.put(participant, key, operation.(value))
      :error -> participant
    end
  end

  defp wire_reference(%ConnectionIntent{connection_type: nil, sip_credential_id: nil} = intent),
    do: Map.drop(intent, [:connection_type, :sip_credential_id])

  defp wire_reference(%ConnectionIntent{sip_credential_id: nil} = intent),
    do: Map.delete(intent, :sip_credential_id)

  defp wire_reference(
         %ServiceReference{connection_type: nil, configuration_revision: nil} = reference
       ),
       do: Map.drop(reference, [:connection_type, :configuration_revision])

  defp wire_reference(reference), do: reference

  # Other missing or extra fields remain invalid under the codec's exact shape check.
  defp upgrade_reference(%ConnectionIntent{} = intent),
    do: intent |> Map.put_new(:connection_type, nil) |> Map.put_new(:sip_credential_id, nil)

  defp upgrade_reference(%{__struct__: ServiceReference} = reference)
       when not is_map_key(reference, :connection_type) and
              not is_map_key(reference, :configuration_revision),
       do: Map.merge(reference, %{connection_type: nil, configuration_revision: nil})

  defp upgrade_reference(reference), do: reference
end
