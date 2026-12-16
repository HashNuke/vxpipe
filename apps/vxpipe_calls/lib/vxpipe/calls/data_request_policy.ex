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
end
