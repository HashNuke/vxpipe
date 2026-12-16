defmodule Vxpipe.CallEngine.DataRequest.DispatchTest do
  use ExUnit.Case, async: false
  alias Vxpipe.CallEngine.DataRequest.Dispatch
  alias Vxpipe.CallEngine.TestDataRequestVoice, as: Voice
  alias Vxpipe.CallEngine.Tool.{Context, DataRequest}
  alias Vxpipe.CallEngine.{TestDataRequestHTTP, TestVoiceToolRoom}

  setup do
    TestVoiceToolRoom.configure()
    TestDataRequestHTTP.configure()
    ctx = Voice.start()
    tool = struct!(Context, Map.merge(ctx.context, %{correlation_id: "one", command_id: nil}))
    Map.put(ctx, :tool, tool)
  end

  test "only one concurrent empty invocation reserves a worker, announces and sends", ctx do
    outcomes =
      1..8
      |> Task.async_stream(fn _ -> DataRequest.execute(%{}, ctx.tool) end,
        max_concurrency: 8,
        timeout: 2_000
      )
      |> Enum.frequencies()

    assert outcomes == %{
             {:ok, {:ok, %{"retry" => false, "status" => "requested"}}} => 1,
             {:ok, {:ok, %{"status" => "requested"}}} => 7
           }

    assert_receive {:registered, worker, attempt}
    assert :sys.get_state(ctx.authority).data_wait.id == attempt.id
    monitor = Process.monitor(worker)
    send(worker, :registered)
    assert_receive {:sent, ^worker, body}
    assert body["request_id"] == attempt.id

    assert {:ok, %{"status" => "pending"}} =
             DataRequest.execute(%{}, %{ctx.tool | tool_call_id: "new"})

    assert {:ok, _} = Voice.respond(Map.put(ctx, :id, attempt.id))
    send(worker, {:ack, 503})
    assert_receive {:DOWN, ^monitor, :process, ^worker, :normal}, 1_000
    refute_received {:registered, _, _}
    refute_received {:sent, _, _}
  end

  test "a reservation queued past the enclosing tool deadline cannot dispatch", ctx do
    alias Vxpipe.CallEngine.Tool.{InvocationBinding, InvocationSupervisor}
    sup = start_supervised!({InvocationSupervisor, activation_id: "lookup", maximum_children: 1})

    binding = %InvocationBinding{
      name: "data_request",
      conversation_mode: :blocking,
      handler: {:platform, DataRequest}
    }

    :ok = :sys.suspend(ctx.writer)

    try do
      {:ok, worker} =
        InvocationSupervisor.start_invocation(sup,
          invocation_id: "queued",
          binding: binding,
          arguments: %{},
          context: ctx.tool,
          reply_to: self(),
          timeout_ms: 250,
          maximum_result_bytes: 4096
        )

      assert_receive {:vxpipe_tool_invocation_finished, ^worker, %{outcome: {:error, _}}}, 1_000
      assert map_size(:sys.get_state(ctx.authority).data_admissions) == 1
    after
      :ok = :sys.resume(ctx.writer)
    end

    assert :sys.get_state(ctx.writer).requests.attempts == %{}
    refute_received {:registered, _, _}
  end

  test "a delayed supervisor start cannot occupy capacity after admission expires" do
    sup =
      start_supervised!(
        {DynamicSupervisor, name: __MODULE__.Supervisor, strategy: :one_for_one, max_children: 1}
      )

    expired = System.monotonic_time(:millisecond) - 1
    assert :ignore = DynamicSupervisor.start_child(sup, {Dispatch, expired})
    assert %{active: 0} = DynamicSupervisor.count_children(sup)
  end

  test "expired and argument-bearing invocations cannot claim a wait", ctx do
    assert {:error, :invalid_arguments} = DataRequest.execute(%{"url" => "ignored"}, ctx.tool)
    expired = %{ctx.tool | deadline_ms: System.monotonic_time(:millisecond) - 1}
    assert {:error, _} = DataRequest.execute(%{}, expired)
    assert :sys.get_state(ctx.authority).data_deadlines == %{}
    refute_received {:registered, _, _}
  end

  test "saturation cannot mask the original receipt or an in-window pending result", ctx do
    sup =
      start_supervised!(
        {DynamicSupervisor, name: __MODULE__.Supervisor, strategy: :one_for_one, max_children: 1}
      )

    assert {:ok, %{"status" => "requested", "retry" => false}} = Dispatch.request(ctx.tool, sup)
    assert_receive {:registered, worker, _}
    assert Dispatch.request(ctx.tool, sup) == {:ok, %{"status" => "requested"}}
    next = %{ctx.tool | tool_call_id: "second"}
    assert Dispatch.request(next, sup) == {:ok, %{"status" => "pending"}}
    assert map_size(:sys.get_state(ctx.writer).requests.attempts) == 1
    send(worker, :registered)
    assert_receive {:sent, ^worker, _}
    send(worker, {:ack, 202})
    refute_received {:registered, _, _}
  end

  test "capacity rejection spends no attempt and starts no wait", ctx do
    sup =
      start_supervised!(
        {DynamicSupervisor, name: __MODULE__.Supervisor, strategy: :one_for_one, max_children: 0}
      )

    assert {:error, :overloaded} = Dispatch.request(ctx.tool, sup)
    assert :sys.get_state(ctx.authority).data_deadlines == %{}
    assert :sys.get_state(ctx.writer).requests.attempts == %{}
    refute_received {:registered, _, _}
  end

  test "losing the worker after acceptance immediately resolves the wait as delivery failure",
       ctx do
    assert {:ok, %{"status" => "requested"}} = DataRequest.execute(%{}, ctx.tool)
    assert_receive {:registered, worker, attempt}
    Process.exit(worker, :kill)
    assert_failure(attempt.id)
  end

  test "a 403 reports delivery failure but does not close the callback window", ctx do
    assert {:ok, %{"status" => "requested"}} = DataRequest.execute(%{}, ctx.tool)
    assert_receive {:registered, worker, attempt}
    send(worker, :registered)
    assert_receive {:sent, ^worker, _}
    send(worker, {:ack, 403})
    assert_failure(attempt.id)
    assert {:ok, _} = Voice.respond(Map.put(ctx, :id, attempt.id))
    refute_received {:sent, _, _}
  end

  defp assert_failure(id) do
    assert_receive {:test_agent_runtime_stream, provider, request}, 1_500

    assert %{
             "event" => "data_request_status",
             "data" => %{
               "outcome" => "delivery_failed",
               "request_id" => ^id,
               "retry_eligible" => false
             }
           } = JSON.decode!(List.last(request.messages).content)

    TestVoiceToolRoom.reply(provider, :listener, nil)
  end
end
