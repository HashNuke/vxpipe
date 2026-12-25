defmodule Vxpipe.Calls.OperatorFlows do
  @moduledoc "Authorized source reads with current revision and publication metadata."
  alias Vxpipe.Calls.{
    FlowAuthorization,
    FlowVoiceSummaries,
    Flows,
    Repositories
  }

  def fetch(authority, tenant, id, options) when is_list(options) do
    requested = Keyword.get(options, :revision)

    with :ok <- authorize(authority, tenant),
         true <- valid_id?(id) and valid_revision?(requested),
         {:ok, repository} <- Repositories.fetch(options, :flow_repository),
         {:ok, next} <- Repositories.call(repository, :next_revision, [tenant, id]),
         true <- is_integer(next) and next > 1,
         {:ok, stored} <- Flows.fetch(tenant, id, requested || next - 1, options),
         true <- stored.tenant_key == tenant and stored.flow_id == id,
         {:ok, published} <- published_revision(repository, tenant, id),
         {:ok, floor} <- allocation_floor(repository, stored, requested) do
      result = %{flow: stored, latest_revision: next - 1, published_revision: published}
      result = if floor > 0, do: Map.put(result, :participant_key_floor, floor), else: result
      {:ok, maybe_include_voice_summaries(result, repository, options)}
    else
      false ->
        if valid_id?(id) and valid_revision?(requested),
          do: {:error, :not_found},
          else: {:error, :invalid_request}

      error ->
        error
    end
  end

  def fetch(_authority, _tenant, _id, _options),
    do: {:error, :installation_operator_required}

  # Historical views never allocate. Managed revisions already carry their own counter.
  defp allocation_floor({module, _context} = repository, stored, nil) do
    if stored.revision > 1 and not Map.has_key?(stored.flow_definition, "participant_key_sequence") and
         Vxpipe.CallEngine.FlowDefinition.supported_schema_version?(stored.schema_version) and
         function_exported?(module, :participant_key_floor, 4) do
      Repositories.call(repository, :participant_key_floor, [
        stored.tenant_key,
        stored.flow_id,
        stored.revision
      ])
    else
      {:ok, 0}
    end
  end

  defp allocation_floor(_repository, _stored, _requested), do: {:ok, 0}

  defp maybe_include_voice_summaries(result, repository, options) do
    with true <- Keyword.get(options, :include_voice_summaries, false),
         {:ok, summaries} <- FlowVoiceSummaries.cached(result.flow, repository) do
      Map.put(result, :voice_summaries, summaries)
    else
      _unavailable -> result
    end
  end

  defp authorize(authority, tenant) do
    case FlowAuthorization.authorize(authority, :read, tenant) do
      {:error, :authoring_authority_required} -> {:error, :installation_operator_required}
      result -> result
    end
  end

  defp published_revision(repository, tenant, id) do
    case Repositories.call(repository, :fetch_published_revision, [tenant, id]) do
      {:ok, stored} -> {:ok, stored.revision}
      {:error, :flow_not_published} -> {:ok, nil}
      error -> error
    end
  end

  defp valid_revision?(nil), do: true
  defp valid_revision?(number), do: is_integer(number) and number in 1..2_147_483_647

  defp valid_id?(id),
    do:
      is_binary(id) and byte_size(id) in 1..128 and String.valid?(id) and
        not String.contains?(id, [<<0>>, "\n", "\r"])
end
