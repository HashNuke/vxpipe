defmodule Vxpipe.Persistence.FlowClaimDigestMigrationTest do
  use Vxpipe.Persistence.DataCase, async: false

  alias Vxpipe.CallEngine.{FlowDefinition, ResolvedCallPlan}
  alias Vxpipe.Calls.CanonicalJSON
  alias Vxpipe.Persistence.ResolvedPlanCodec
  alias Vxpipe.Persistence.Repo.Migrations.RenameFlowClaimDigests

  Code.require_file(
    Path.expand(
      "../../../priv/repo/migrations/20261204000400_rename_flow_claim_digests.exs",
      __DIR__
    )
  )

  test "preserves retries for implicit and explicit destinations and the original requested flow ID" do
    Repo.query!("CREATE TEMP TABLE flow_revisions (id bigint PRIMARY KEY, flow_id bigint)")
    Repo.query!("INSERT INTO flow_revisions VALUES (3, 12)")

    Repo.query!(
      "CREATE TEMP TABLE calls (id bigint PRIMARY KEY, flow_revision_id bigint, resolved_plan bytea, initial_variables jsonb, to_number text, idempotency_digest bytea)"
    )

    variables = %{"call_spec_id" => "customer-supplied"}
    to = "+15555550123"

    requests = [
      {1, "12", nil},
      {2, "12", to},
      {3, "historical-public-id", nil}
    ]

    for {id, flow_id, requested_to} <- requests do
      plan =
        struct(ResolvedCallPlan,
          flow_id: flow_id,
          schema_version: FlowDefinition.schema_version()
        )

      Repo.query!(
        "INSERT INTO calls VALUES ($1, 3, $2, $3, $4, $5)",
        [
          id,
          ResolvedPlanCodec.encode(plan),
          variables,
          to,
          digest("call_spec_id", flow_id, variables, requested_to)
        ]
      )
    end

    for {direction, key} <- [up: "flow_id", down: "call_spec_id"] do
      Repo.transaction(fn ->
        Ecto.Migration.Runner.run(
          Repo,
          Repo.config(),
          20_261_204_000_400,
          RenameFlowClaimDigests,
          :forward,
          direction,
          direction,
          log: false
        )
      end)

      for {id, flow_id, requested_to} <- requests do
        expected = digest(key, flow_id, variables, requested_to)

        assert [[^expected]] =
                 Repo.query!("SELECT idempotency_digest FROM calls WHERE id=$1", [id]).rows
      end
    end
  end

  defp digest(key, id, variables, to) do
    request = %{key => id, "initial_variables" => variables}
    request = if to, do: Map.put(request, "to", to), else: request
    :crypto.hash(:sha256, CanonicalJSON.encode!(request))
  end
end
