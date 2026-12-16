defmodule Vxpipe.CallEngine.DataRequest.SettlementTest do
  use ExUnit.Case, async: true
  import Vxpipe.CallEngine.DataRequestFixture
  alias Vxpipe.CallEngine.CallVariables
  alias Vxpipe.CallEngine.DataRequest.Access

  test "two participants sharing a destination and tool call ID spend independent retry budgets" do
    {writer, first, destination} = data_room(second: true)
    second = %{first | agent_participant_id: "part_second", activation_id: "act_second"}
    {:dispatch, a} = CallVariables.request_data(writer, first)
    {:dispatch, b} = CallVariables.request_data(writer, second)
    assert a.id != b.id
    refute a.retry? or b.retry?

    expire(writer, first)
    assert {:ok, :requested} = CallVariables.request_data(writer, first)
    returned = %{first | activation_id: "returned", tool_call_id: "retry"}
    {:dispatch, next} = CallVariables.request_data(writer, returned)
    assert next.retry? and next.id != a.id
    assert {:ok, :pending} = CallVariables.request_data(writer, %{second | tool_call_id: "retry"})

    assert {:error, :expired} =
             CallVariables.patch(writer, callback(a, destination), a.id, %{
               "customer" => %{"found" => true}
             })

    expire(writer, first)

    assert {:ok, :exhausted} =
             CallVariables.request_data(writer, %{returned | tool_call_id: "last"})

    expire(writer, second)
    assert {:ok, :pending} = CallVariables.request_data(writer, %{second | tool_call_id: "retry"})
    {:dispatch, fresh} = CallVariables.request_data(writer, %{second | tool_call_id: "fresh"})
    assert fresh.retry? and fresh.id != b.id

    assert {:ok, %{success: true, global_revision: 1}} =
             CallVariables.patch(writer, callback(fresh, destination), fresh.id, %{
               "customer" => %{"verified" => true}
             })

    expire(writer, second)

    assert {:ok, :succeeded} =
             CallVariables.request_data(writer, %{second | activation_id: "back"})

    assert {:ok, :exhausted} =
             CallVariables.request_data(writer, %{first | activation_id: "back"})
  end

  test "a racing silent evidence edit always leaves the protected tool closed and no event pending" do
    {writer, ctx, destination} = data_room(protected: true, evidence: ["intake"])
    {:dispatch, request} = CallVariables.request_data(writer, ctx)
    values = %{"customer" => %{"found" => true, "id" => "verified"}}

    api =
      Map.merge(Map.take(request, [:tenant_id, :call_id, :incarnation_id]), %{
        source: :api,
        principal_id: "editor",
        outputs: destination.fields
      })

    settle = fn ->
      CallVariables.patch(writer, callback(request, destination), request.id, values)
    end

    edit = fn ->
      CallVariables.patch(writer, api, "edit", %{"intake" => %{"note" => "changed"}})
    end

    [{:ok, outcome}, {:ok, {:ok, update}}] =
      [settle, edit]
      |> Task.async_stream(fn f -> f.() end, max_concurrency: 2, timeout: 5000)
      |> Enum.to_list()

    case outcome do
      {:ok, %{global_revision: 1, event_id: event}} ->
        assert update.global_revision == 2
        assert {:ok, %{event_id: ^event, queued_at: nil, superseded_at: %DateTime{}}} = settle.()

      {:error, :expired} ->
        assert update.global_revision == 1
        assert {:error, :expired} = settle.()
    end

    assert %{"customer" => %{"found" => nil}, "intake" => %{"note" => "changed"}} =
             CallVariables.briefing_values(writer)

    assert :sys.get_state(writer).requests.pending == %{}

    refute Access.allowed?(
             ctx.incarnation_id,
             ctx.source_participant_id,
             {ctx.connection_id, ctx.attachment},
             {:tool, "lookup", %{"id" => "verified"}}
           )
  end

  # Simulate the passage of more than five minutes for just one owner.
  defp expire(writer, ctx) do
    :sys.replace_state(writer, fn state ->
      put_in(
        state.requests.owners[ctx.agent_participant_id].lifecycle.deadline,
        System.monotonic_time(:millisecond) - 400_000
      )
    end)
  end
end
