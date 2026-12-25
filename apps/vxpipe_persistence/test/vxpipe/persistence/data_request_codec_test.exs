defmodule Vxpipe.Persistence.DataRequestCodecTest do
  use ExUnit.Case, async: true

  alias Vxpipe.CallEngine.{FlowDefinition, ResolvedCallPlan}
  alias Vxpipe.Persistence.ResolvedPlanCodec

  test "a pre-mode data request decodes as agent-directed with the same plan bytes" do
    plan = plan(:agent)
    legacy = update_in(plan.data_requests["desk"].settings, &Map.delete(&1, :retry_mode))

    stored =
      legacy
      |> Map.drop([:diagnostic, :phone_handler])
      |> :erlang.term_to_binary([:deterministic])

    assert {:ok, ^plan} = ResolvedPlanCodec.decode(stored)
    assert ResolvedPlanCodec.encode(plan) == stored
  end

  test "automatic retry policy survives storage and affects the pinned plan digest" do
    plan = plan(:automatic)
    stored = ResolvedPlanCodec.encode(plan)
    refute stored == ResolvedPlanCodec.encode(plan(:agent))
    assert {:ok, ^plan} = ResolvedPlanCodec.decode(stored)
  end

  test "the upgrade still rejects a binding missing an unrelated field" do
    plan = plan(:agent)

    invalid =
      update_in(plan.data_requests["desk"].settings, &Map.drop(&1, [:retry_mode, :retry_limit]))

    assert {:error, :invalid_stored_call_plan} =
             ResolvedPlanCodec.decode(:erlang.term_to_binary(invalid, [:deterministic]))
  end

  defp plan(mode) do
    settings = %Vxpipe.CallEngine.Flow.DataRequest{
      url: "https://example.test/decide",
      timeout_seconds: 18,
      retry_limit: 1,
      retry_mode: mode,
      success_field: %{section: "card", variable: "verified"}
    }

    struct!(ResolvedCallPlan.__struct__(),
      schema_version: FlowDefinition.schema_version(),
      participants: %{},
      data_requests: %{"desk" => %{settings: settings}}
    )
  end
end
