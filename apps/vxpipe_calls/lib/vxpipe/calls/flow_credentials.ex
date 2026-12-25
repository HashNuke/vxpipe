defmodule Vxpipe.Calls.FlowCredentials do
  @moduledoc false

  alias Vxpipe.CallEngine.{FlowDefinition, Error, ResolvedCallPlan}
  alias Vxpipe.CallEngine.Flow.CapabilityRequirements

  alias Vxpipe.Calls.{
    FlowRevision,
    ProviderAuth,
    ProviderCredential,
    ProviderCredentials,
    Repositories,
    ResolvedProviderCredential,
    TelephonyPlanBindings,
    TelephonyServices
  }

  def with_active(%FlowRevision{} = revision, options, operation) do
    with {:ok, flow_definition} <-
           FlowDefinition.new(revision.flow_definition,
             resource_id: revision.flow_id,
             revision: revision.revision
           ) do
      with_active(flow_definition, revision.tenant_key, options, operation)
    end
  end

  def with_active(
        %FlowRevision{} = revision,
        %ResolvedCallPlan{} = plan,
        options,
        operation
      ) do
    with true <- revision.tenant_key == plan.tenant_id,
         {:ok, flow_definition} <-
           FlowDefinition.new(revision.flow_definition,
             resource_id: revision.flow_id,
             revision: revision.revision
           ) do
      TelephonyPlanBindings.with_active(plan, options, fn ->
        with_active_capabilities(
          flow_definition,
          revision.tenant_key,
          options,
          operation,
          plan.credential_bindings
        )
      end)
    else
      false -> unavailable(["tenant_id"])
      error -> error
    end
  end

  def with_active(%FlowDefinition{} = flow_definition, tenant_key, options, operation) do
    with_active_services(flow_definition, tenant_key, options, fn ->
      with_active_capabilities(flow_definition, tenant_key, options, operation)
    end)
  end

  defp with_active_capabilities(flow_definition, tenant_key, options, operation, bindings \\ nil) do
    requirements =
      flow_definition
      |> CapabilityRequirements.credential_groups()
      |> Enum.map(fn [first | _] = uses ->
        selection = first.selection

        requirement =
          authoring_requirement(
            %{
              provider: selection.provider,
              name: selection.credential_name,
              path: first.path,
              consumers: consumer_details(uses)
            },
            options
          )

        if is_map(bindings) do
          Map.put(
            requirement,
            :identity,
            Map.get(bindings, {selection.provider, selection.credential_name})
          )
        else
          requirement
        end
      end)

    case requirements do
      [] ->
        operation.()

      [first | _] ->
        case Repositories.fetch(options, :provider_credential_repository) do
          {:ok, repository} ->
            case Repositories.call(repository, :with_active, [tenant_key, requirements, operation]) do
              {:error, {:provider_credential_unavailable, path}} ->
                unavailable(path, consumers_at(requirements, path))

              {:error, {:telephony_caller_id_missing, path}} ->
                caller_id_missing(path)

              {:error, {:provider_service_forbidden, path}} ->
                forbidden(path, consumers_at(requirements, path))

              result ->
                result
            end

          {:error, _reason} ->
            unavailable(first.path, first.consumers)
        end
    end
  end

  def pin(%FlowDefinition{} = flow_definition, %ResolvedCallPlan{} = plan, options) do
    flow_definition
    |> CapabilityRequirements.credential_groups()
    |> Enum.reduce_while({:ok, %{}}, fn [first | _] = uses, {:ok, bindings} ->
      selection = first.selection

      case resolve(plan.tenant_id, selection, options) do
        {:ok, resolved} ->
          identity = ProviderCredential.binding_identity(resolved.credential)

          {:cont,
           {:ok, Map.put(bindings, {selection.provider, selection.credential_name}, identity)}}

        {:error, _reason} ->
          {:halt, unavailable(first.path, consumer_details(uses))}
      end
    end)
    |> case do
      {:ok, bindings} -> {:ok, %{plan | credential_bindings: bindings}}
      error -> error
    end
  end

  def check(%FlowDefinition{} = flow_definition, tenant_key, options) do
    with :ok <- check_capabilities(flow_definition, tenant_key, options) do
      flow_definition
      |> service_requirements()
      |> Enum.reduce_while(:ok, fn requirement, :ok ->
        case authorized_snapshot(tenant_key, requirement.name, requirement.path, options) do
          {:ok, snapshot} ->
            if TelephonyServices.meets_requirement?(snapshot.service, requirement),
              do: {:cont, :ok},
              else: {:halt, unavailable(requirement.path)}

          error ->
            {:halt, error}
        end
      end)
    end
  end

  def authorized_snapshot(tenant, name, path, options) do
    case TelephonyServices.resolve(tenant, name, options) do
      {:ok, snapshot} ->
        if ProviderCredential.allowed_owner?(
             snapshot.credential.credential,
             Keyword.get(options, :service_authoring_owner)
           ),
           do: {:ok, snapshot},
           else: forbidden(path)

      {:error, _} ->
        unavailable(path)
    end
  end

  defp check_capabilities(flow_definition, tenant_key, options) do
    flow_definition
    |> CapabilityRequirements.credential_groups()
    |> Enum.reduce_while(:ok, fn [first | _] = uses, :ok ->
      case resolve(tenant_key, first.selection, options) do
        {:ok, _credential} ->
          {:cont, :ok}

        {:error, :provider_service_forbidden} ->
          {:halt, forbidden(first.path, consumer_details(uses))}

        {:error, _reason} ->
          {:halt, unavailable(first.path, consumer_details(uses))}
      end
    end)
  end

  defp with_active_services(flow_definition, tenant_key, options, operation) do
    case service_requirements(flow_definition, Keyword.get(options, :outbound_number_required?, false)) do
      [] ->
        operation.()

      [first | _] = requirements ->
        requirements =
          Enum.map(requirements, fn requirement ->
            requirement
            |> pin_caller_id_service(Keyword.get(options, :caller_id_service_references, %{}))
            |> authoring_requirement(options)
            |> Map.put(:publishing?, Keyword.get(options, :telephony_publication?, false))
          end)

        case TelephonyServices.with_active(tenant_key, requirements, options, operation) do
          {:error, {:provider_service_forbidden, path}} ->
            forbidden(path)

          {:error, {:provider_credential_unavailable, path}} ->
            unavailable(path)

          {:error, {:telephony_caller_id_missing, path}} ->
            caller_id_missing(path)

          {:error, reason}
          when reason in [:repository_unavailable, :telephony_services_unavailable] ->
            unavailable(first.path)

          result ->
            result
        end
    end
  end

  defp service_requirements(flow_definition, require_outbound \\ false) do
    flow_definition.participants
    |> Enum.flat_map(fn
      {ref, %{connection: %{service: service} = connection}} when is_binary(service) ->
        [
          %{
            name: service,
            sip_credential_id: connection.sip_credential_id,
            path: ["participants", ref, "connection", "service"],
            outbound_required?:
              require_outbound and flow_definition.direction == :outgoing and
                flow_definition.entry_caller == ref
          }
        ]

      _local ->
        []
    end)
    |> Enum.sort_by(&{&1.name, not &1.outbound_required?, &1.path})
    |> Enum.uniq_by(&{&1.name, &1.sip_credential_id})
  end

  def resolve(tenant_key, selection, options) do
    with {:ok, %ResolvedProviderCredential{} = resolved} <-
           ProviderCredentials.resolve(
             tenant_key,
             selection.provider,
             selection.credential_name,
             options
           ),
         credential <- resolved.credential,
         true <- ProviderCredential.available_to?(credential, tenant_key),
         true <- credential.provider == selection.provider,
         true <- credential.name == selection.credential_name and credential.status == :active,
         :ok <- ProviderAuth.validate(credential.provider, credential.auth_kind, resolved.payload) do
      if ProviderCredential.allowed_owner?(
           credential,
           Keyword.get(options, :service_authoring_owner)
         ),
         do: {:ok, resolved},
         else: {:error, :provider_service_forbidden}
    else
      _unavailable -> {:error, :provider_credential_unavailable}
    end
  end

  defp pin_caller_id_service(%{name: name} = requirement, references)
       when is_map_key(references, name),
       do: Map.put(requirement, :reference, Map.fetch!(references, name))

  defp pin_caller_id_service(requirement, _references), do: requirement

  defp authoring_requirement(requirement, options) do
    case Keyword.get(options, :service_authoring_owner) do
      nil -> requirement
      owner -> Map.put(requirement, :allowed_owner, owner)
    end
  end

  defp consumer_details(uses) do
    Enum.map(uses, fn use ->
      %{"owner" => use.owner, "purpose" => Atom.to_string(use.purpose), "path" => use.path}
    end)
  end

  defp consumers_at(requirements, path) do
    Enum.find_value(requirements, [], fn requirement ->
      if requirement.path == path, do: requirement.consumers
    end)
  end

  defp error_details(path, []), do: %{"path" => path}
  defp error_details(path, consumers), do: %{"path" => path, "consumers" => consumers}

  defp forbidden(path, consumers \\ []) do
    {:error,
     Error.new(
       :provider_service_forbidden,
       "This author cannot reference a platform-only service.",
       details: error_details(path, consumers)
     )}
  end

  def unavailable(path, consumers \\ []) do
    {:error,
     Error.new(
       :provider_credential_unavailable,
       "The selected tenant provider credential is unavailable.",
       details: error_details(path, consumers)
     )}
  end

  defp caller_id_missing(path) do
    {:error,
     Error.new(
       :telephony_caller_id_missing,
       "The selected telephony service has no outbound caller ID number.",
       details: %{"path" => path}
     )}
  end
end
