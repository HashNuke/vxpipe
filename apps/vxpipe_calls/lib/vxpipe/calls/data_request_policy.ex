defmodule Vxpipe.Calls.DataRequestPolicy do
  @moduledoc "Resolves approved exports and narrows each destination to the binding's own protected field."
  alias Vxpipe.CallEngine.Flow.DataRequest
  alias Vxpipe.CallEngine.FlowValidation
  alias Vxpipe.Calls.Repositories

  def editor(tenant, options) do
    case Repositories.fetch(options, :data_destination_repository) do
      {:ok, repo} ->
        Repositories.call(repo, :list, [tenant])
        |> Enum.filter(&(&1.tenant == tenant))
        |> Enum.map(&Map.take(&1, [:url, :fields]))

      _ ->
        nil
    end
  end

  def publication(flow, tenant, options) do
    with {:ok, bindings} <- resolve(flow.participants, tenant, options) do
      if bindings == %{} or (is_binary(flow.name) and String.trim(flow.name) != ""),
        do: {:ok, bindings},
        else:
          FlowValidation.invalid(
            :invalid_flow,
            "The flow is invalid.",
            ["name"],
            "is required for data requests"
          )
    end
  end

  def resolve(participants, tenant, options) do
    requests =
      for {key, owner} <- participants,
          {_, %{settings: %DataRequest{} = settings}} <- owner.tools,
          do: {key, settings}

    reserved = MapSet.new(requests, fn {_, settings} -> settings.success_field end)

    Enum.reduce_while(requests, {:ok, %{}}, fn {key, settings}, {:ok, bindings} ->
      with true <- approved?(settings.export_approved),
           {:ok, repo} <- Repositories.fetch(options, :data_destination_repository),
           {:ok, %{tenant: ^tenant} = destination} <-
             Repositories.call(repo, :resolve, [tenant, settings.url]),
           true <- destination.url == settings.url,
           field = settings.success_field,
           true <- field.variable in Map.get(destination.fields, field.section, []) do
        outputs = narrow(destination.fields, MapSet.delete(reserved, field))
        binding = %{settings: settings, destination: destination, outputs: outputs}
        {:cont, {:ok, Map.put(bindings, key, binding)}}
      else
        _ ->
          {:halt,
           FlowValidation.invalid(
             :invalid_flow,
             "The flow is invalid.",
             ["participants", key, "tools", "data_request", "settings"],
             "approve export and choose an active destination with permission for the success field"
           )}
      end
    end)
  end

  @doc false
  def approved?(true), do: true
  def approved?(_), do: false

  defp narrow(fields, reserved) do
    for {section, values} <- fields,
        allowed =
          Enum.reject(values, &MapSet.member?(reserved, %{section: section, variable: &1})),
        allowed != [],
        into: %{},
        do: {section, allowed}
  end

  def pin(flow, revision, plan, options) do
    with {:ok, bindings} <- resolve(flow.participants, revision.tenant_key, options) do
      if bindings == %{} do
        {:ok, plan}
      else
        pin_publication(flow, revision, plan, bindings)
      end
    end
  end

  defp pin_publication(flow, revision, plan, bindings) do
    with %{version: version, revision: selected} when selected == revision.revision <-
           revision.publication,
         true <- not is_nil(revision.published_at),
         identity = %{name: flow.name, flow_id: revision.flow_id, published_version: version},
         prepared = %{
           plan
           | data_requests:
               Map.new(bindings, fn {key, value} -> {key, Map.put(value, :flow, identity)} end)
         },
         true <- Vxpipe.CallEngine.DataRequest.Plan.valid?(prepared) do
      {:ok, prepared}
    else
      _ ->
        FlowValidation.invalid(
          :invalid_flow,
          "The flow is invalid.",
          ["participants"],
          "data requests need a named published flow and an unseeded success field"
        )
    end
  end
end
