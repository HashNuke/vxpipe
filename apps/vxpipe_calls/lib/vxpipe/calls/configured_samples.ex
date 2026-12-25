defmodule Vxpipe.Calls.ConfiguredSamples do
  @moduledoc "Actual-actor preparation of configured browser samples without ambient keys or runtime state."

  alias Vxpipe.CallEngine.FlowDefinition

  alias Vxpipe.Calls.{
    Admissions,
    CallClaims,
    CallManagementAuthorization,
    FlowAuthoring,
    Flows,
    PreparedCall,
    Repositories
  }

  alias Vxpipe.Identity.Principal

  def prepare(actor, config, options \\ [])

  def prepare(%Principal{} = actor, %{tenant_key: tenant} = config, options)
      when is_list(options) do
    with :ok <- CallManagementAuthorization.authorize(actor, tenant),
         {:ok, flow_definition} <- flow_definition(config),
         :ok <- web_entry(flow_definition),
         {:ok, selected} <- ensure_flow(actor, tenant, flow_definition, options),
         {:ok, call} <-
           CallClaims.claim(
             actor,
             tenant,
             selected.flow_id,
             config.initial_variables,
             nil,
             nil,
             Keyword.put(options, :expected_flow_revision, selected.revision)
           ) do
      Admissions.issue_call_token(actor, tenant, call.id, nil, options)
    end
  end

  def prepare(_actor, _config, _options), do: {:error, :forbidden}

  def transfer(actor, config, tenant, call_id, options \\ [])

  def transfer(%Principal{} = actor, %{tenant_key: configured} = config, tenant, call_id, options)
      when is_list(options) do
    with :ok <- CallManagementAuthorization.authorize(actor, configured),
         :ok <- target(configured, tenant, call_id),
         {:ok, ref} <- transfer_ref(config),
         {:ok, flow_definition} <- flow_definition(config),
         {:ok, repository} <- Repositories.fetch(options, :flow_repository),
         {:ok, [id]} <-
           Repositories.call(repository, :find_by_original_name, [tenant, flow_definition["name"]]),
         {:ok, %PreparedCall{tenant_key: ^tenant, id: ^call_id, flow_id: ^id} = call} <-
           Admissions.fetch(tenant, call_id, options),
         {:ok, key} <- transfer_key(call, ref) do
      Admissions.issue_call_token(actor, tenant, call_id, key, options)
    else
      {:ok, _other} -> {:error, :not_found}
      error -> error
    end
  end

  def transfer(_actor, _config, _tenant, _call_id, _options), do: {:error, :forbidden}

  defp flow_definition(%{flow: flow_definition, initial_variables: variables})
       when is_map(flow_definition) and is_map(variables) do
    normalized = flow_definition |> JSON.encode!() |> JSON.decode!()

    case normalized["name"] do
      name when is_binary(name) and byte_size(name) in 1..256 -> {:ok, normalized}
      _invalid -> {:error, :invalid_sample_configuration}
    end
  end

  defp flow_definition(_config), do: {:error, :invalid_sample_configuration}

  defp web_entry(flow_definition) do
    with {:ok, flow_definition} <- FlowDefinition.new(flow_definition, resource_id: "configured-sample", revision: 1),
         :incoming <- flow_definition.direction,
         %{connection: %{service: :web, mode: :receive, admission: :start_call}} <-
           Map.fetch!(flow_definition.participants, flow_definition.entry_caller) do
      :ok
    else
      _invalid -> {:error, :invalid_sample_configuration}
    end
  end

  defp ensure_flow(actor, tenant, flow_definition, options) do
    :global.trans({{__MODULE__, tenant}, self()}, fn ->
      with {:ok, repository} <- Repositories.fetch(options, :flow_repository),
           {:ok, ids} <-
             Repositories.call(repository, :find_by_original_name, [tenant, flow_definition["name"]]) do
        ensure_revision(ids, actor, tenant, flow_definition, repository, options)
      end
    end)
  end

  defp ensure_revision([], actor, tenant, flow_definition, _repository, options) do
    with {:ok, draft} <- FlowAuthoring.save(actor, tenant, flow_definition, options),
         {:ok, published} <-
           FlowAuthoring.publish(actor, tenant, draft.flow_id, draft.revision, options) do
      {:ok, published}
    end
  end

  defp ensure_revision([id], actor, tenant, flow_definition, repository, options) do
    case Repositories.call(repository, :fetch_published_revision, [tenant, id]) do
      {:ok, %{tenant_key: ^tenant, flow_id: ^id, flow_definition: ^flow_definition} = published} ->
        {:ok, published}

      {:ok, _different} ->
        {:error, :sample_flow_conflict}

      {:error, :flow_not_published} ->
        publish_draft(actor, tenant, id, flow_definition, repository, options)

      error ->
        error
    end
  end

  defp ensure_revision(_ambiguous, _actor, _tenant, _source, _repository, _options),
    do: {:error, :sample_flow_conflict}

  defp publish_draft(actor, tenant, id, flow_definition, repository, options) do
    with {:ok, next} <- Repositories.call(repository, :next_revision, [tenant, id]),
         {:ok, %{tenant_key: ^tenant, flow_id: ^id, flow_definition: ^flow_definition} = draft} <-
           Flows.fetch(tenant, id, next - 1, options),
         {:ok, published} <- FlowAuthoring.publish(actor, tenant, id, draft.revision, options) do
      {:ok, published}
    else
      {:ok, _different} -> {:error, :sample_flow_conflict}
      error -> error
    end
  end

  defp target(tenant, tenant, id) when is_binary(id) and byte_size(id) in 1..128, do: :ok

  defp target(_configured, tenant, id) when not is_binary(tenant) or not is_binary(id),
    do: {:error, :invalid_sample_target}

  defp target(_configured, _tenant, _id), do: {:error, :not_found}

  defp transfer_ref(%{transfer_participant: ref}) when is_binary(ref) and byte_size(ref) > 0,
    do: {:ok, ref}

  defp transfer_ref(_config), do: {:error, :disabled}

  defp transfer_key(call, ref) do
    with [{key, ^ref}] <-
           Enum.filter(call.participant_routes, fn {_key, participant} -> participant == ref end),
         %{connection: %{service: :web, mode: :receive, admission: :transfer}} <-
           Map.get(call.plan.participants, ref) do
      {:ok, key}
    else
      _invalid -> {:error, :participant_not_found}
    end
  end
end
