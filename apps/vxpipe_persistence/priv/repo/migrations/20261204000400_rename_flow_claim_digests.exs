defmodule Vxpipe.Persistence.Repo.Migrations.RenameFlowClaimDigests do
  use Ecto.Migration

  alias Vxpipe.Calls.CanonicalJSON
  alias Vxpipe.Persistence.ResolvedPlanCodec

  def up, do: migrate("call_spec_id", "flow_id")
  def down, do: migrate("flow_id", "call_spec_id")

  defp migrate(old, new) do
    repo().query!("LOCK TABLE calls IN SHARE ROW EXCLUSIVE MODE", [], log: false)

    sql = """
    SELECT c.id, r.flow_id::text, c.resolved_plan, c.initial_variables, c.to_number, c.idempotency_digest
    FROM calls c JOIN flow_revisions r ON r.id = c.flow_revision_id
    WHERE c.idempotency_digest IS NOT NULL
    """

    Ecto.Adapters.SQL.stream(repo(), sql, [], max_rows: 4, log: false)
    |> Enum.each(fn %{rows: rows} ->
      Enum.each(rows, &update_claim(&1, old, new))
    end)
  end

  defp update_claim([id, current_id, plan_bytes, variables, number, stored], old, new) do
    # Fixed-number flows store the dialled number even when the request omitted
    # "to". Plans predating integer flow IDs pin the original public ID.
    {:ok, plan} = ResolvedPlanCodec.decode(plan_bytes)

    candidates =
      for flow_id <- Enum.uniq([current_id, plan.flow_id]), to <- Enum.uniq([nil, number]) do
        request = %{old => flow_id, "initial_variables" => variables}
        if to, do: Map.put(request, "to", to), else: request
      end

    case Enum.find(candidates, &(digest(&1) == stored)) do
      nil ->
        raise Ecto.MigrationError,
              "Cannot verify the original idempotency digest for call row #{id}"

      original ->
        {flow_id, request} = Map.pop!(original, old)
        updated = digest(Map.put(request, new, flow_id))

        repo().query!("UPDATE calls SET idempotency_digest = $1 WHERE id = $2", [updated, id],
          log: false
        )
    end
  end

  defp digest(request), do: :crypto.hash(:sha256, CanonicalJSON.encode!(request))
end
