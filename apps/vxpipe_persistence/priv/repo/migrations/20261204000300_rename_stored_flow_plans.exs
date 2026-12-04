defmodule Vxpipe.Persistence.Repo.Migrations.RenameStoredFlowPlans do
  use Ecto.Migration

  # ETF stores module names and struct field names as atoms. Keep this vocabulary
  # fixed: strings inside prompts, participant IDs, variables and JSON schemas
  # belong to the author and must round-trip byte for byte.
  @types ~w(CallVariables Capabilities CapabilityRequirements CapabilitySelection
            ConnectionIntent Direction Guardrails GuardrailQuestion MediaPolicy
            NumberFromVariable OpeningAudio Participant ToolSelection ToolVisibility
            TransferHistory TransferPolicy VariablePermissions VariableSchema VariableSection WaitSounds)
  @modules Map.new(@types, fn type ->
             {Module.concat(Vxpipe.CallEngine.CallSpec, type),
              Module.concat(Vxpipe.CallEngine.Flow, type)}
           end)
  @renames Map.merge(@modules, %{
             Vxpipe.CallEngine.CallSpec => Vxpipe.CallEngine.Flow,
             Vxpipe.CallEngine.CallSpecCompiler => Vxpipe.CallEngine.FlowCompiler,
             call_spec_id: :flow_id,
             call_spec_revision: :flow_revision,
             call_spec_key: :flow_key,
             source_call_spec_key: :source_flow_key,
             destination_call_spec_key: :destination_flow_key
           })

  def up, do: migrate(@renames)
  def down, do: migrate(Map.new(@renames, fn {old, new} -> {new, old} end))

  defp migrate(names) do
    Vxpipe.CallEngine.ResolvedCallPlan.ensure_data_loaded!()
    Code.ensure_loaded!(Vxpipe.Persistence.ResolvedPlanCodec)
    repo().query!("LOCK TABLE calls IN SHARE ROW EXCLUSIVE MODE", [], log: false)

    # A single plan can contain megabytes of compiled provider tool schemas.
    Ecto.Adapters.SQL.stream(repo(), "SELECT id, resolved_plan FROM calls", [],
      max_rows: 4,
      log: false
    )
    |> Enum.each(fn %{rows: rows} ->
      Enum.each(rows, fn [id, bytes] ->
        term = decode!(bytes, id)
        updated = rename_term(term, names)

        if term != updated do
          encoded = :erlang.term_to_binary(updated, [:deterministic])
          # The admission digest identifies the plan pinned at call creation.
          repo().query!("UPDATE calls SET resolved_plan = $1 WHERE id = $2", [encoded, id],
            log: false
          )
        end
      end)
    end)
  end

  defp decode!(bytes, id) do
    :erlang.binary_to_term(bytes, [:safe])
  rescue
    ArgumentError -> raise Ecto.MigrationError, "Cannot decode stored plan for call row #{id}"
  end

  defp rename_term(value, names) when is_map(value) do
    Map.new(Map.to_list(value), fn {key, nested} ->
      {rename_term(key, names), rename_term(nested, names)}
    end)
  end

  defp rename_term(value, names) when is_list(value), do: Enum.map(value, &rename_term(&1, names))

  defp rename_term(value, names) when is_tuple(value),
    do: value |> Tuple.to_list() |> rename_term(names) |> List.to_tuple()

  defp rename_term(value, names) when is_atom(value), do: Map.get(names, value, value)
  defp rename_term(value, _names), do: value
end
