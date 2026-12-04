defmodule Vxpipe.Persistence.StoredFlowPlanMigrationTest do
  use Vxpipe.Persistence.DataCase, async: false

  alias Vxpipe.Persistence.Repo.Migrations.RenameStoredFlowPlans

  Code.require_file(
    Path.expand(
      "../../../priv/repo/migrations/20261204000300_rename_stored_flow_plans.exs",
      __DIR__
    )
  )

  test "migrates pinned struct identities and transfer target keys without renaming authored data" do
    Repo.query!(
      "CREATE TEMP TABLE calls (id bigint PRIMARY KEY, resolved_plan bytea) ON COMMIT DROP"
    )

    original = %{
      __struct__: Vxpipe.CallEngine.ResolvedCallPlan,
      call_spec_id: "12",
      call_spec_revision: 7,
      participants: %{
        "call_spec_id" => %{
          __struct__: Vxpipe.CallEngine.CallSpec.Participant,
          call_spec_key: "call_spec_id"
        }
      },
      targets: [%{call_spec_key: "call_spec_id"}]
    }

    encoded = :erlang.term_to_binary(original, [:deterministic])
    Repo.query!("INSERT INTO calls VALUES (1, $1)", [encoded])
    migrate(:up)

    assert [[migrated]] = Repo.query!("SELECT resolved_plan FROM calls").rows

    assert %{
             flow_id: "12",
             flow_revision: 7,
             participants: %{
               "call_spec_id" => %Vxpipe.CallEngine.Flow.Participant{flow_key: "call_spec_id"}
             },
             targets: [%{flow_key: "call_spec_id"}]
           } = :erlang.binary_to_term(migrated, [:safe])

    migrate(:down)
    assert [[^encoded]] = Repo.query!("SELECT resolved_plan FROM calls").rows
  end

  defp migrate(direction) do
    Repo.transaction(fn ->
      Ecto.Migration.Runner.run(
        Repo,
        Repo.config(),
        20_261_204_000_300,
        RenameStoredFlowPlans,
        :forward,
        direction,
        direction,
        log: false
      )
    end)
  end
end
