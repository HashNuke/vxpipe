defmodule Vxpipe.CallEngine.DataRequest.ReceiptRecorderTest do
  use ExUnit.Case, async: false
  import Vxpipe.CallEngine.DataRequestFixture
  alias Vxpipe.CallEngine.CallVariables
  alias Vxpipe.CallEngine.DataRequest.ReceiptRecorder
  @moduletag capture_log: true

  def record(owner, pin, digest, receipt) do
    ref = Process.monitor(owner)
    send(owner, {:persist, self(), pin, digest, receipt})

    receive do
      :ack -> {:ok, receipt}
      :retry -> {:error, :unavailable}
      {:DOWN, ^ref, :process, _, _} -> {:error, :not_found}
    after
      5_000 -> {:error, :unavailable}
    end
  end

  setup do
    {writer, context, pin} = data_room(data_request_source: {__MODULE__, self()})
    {:dispatch, attempt} = CallVariables.request_data(writer, context)
    principal = Map.put(callback(attempt, pin), :recipient_activation_id, "act_return")
    values = %{"customer" => %{"found" => false, "id" => "customer-2"}}
    {:ok, digest} = Vxpipe.CallEngine.external_variable_digest(values)
    {:ok, receipt} = CallVariables.patch(writer, principal, attempt.id, values)
    assert_receive {:vxpipe_data_request, notice}
    _ = :sys.get_state(ReceiptRecorder)
    %{writer: writer, notice: notice, receipt: receipt, digest: digest, pin: pin}
  end

  test "a recorder restart retains a committed response until its writer exits", ctx do
    stop_process(Process.whereis(ReceiptRecorder))
    stop_process(ctx.writer)
    final = withdrawn(ctx)
    assert final.event_id == ctx.receipt.event_id
  end

  test "the queue timestamp survives a lost acknowledgement and a killed database worker", ctx do
    {:ok, _, token} = CallVariables.data_event(ctx.writer, ctx.notice, :prepare)
    :ok = CallVariables.data_event(ctx.writer, ctx.notice, {:accept, token})
    assert_receive {:persist, first, pin, digest, %{queued_at: %DateTime{} = time} = final}, 1_000
    assert final == %{ctx.receipt | queued_at: time}
    send(first, :retry)
    assert_receive {:persist, second, ^pin, ^digest, ^final}, 1_000
    stop_process(second)
    stop_process(ctx.writer)
    assert_receive {:persist, recovered, ^pin, ^digest, ^final}, 2_000
    send(recovered, :ack)
    refute_receive {:persist, _, _, _, _}
  end

  test "a full worker pool cannot discard withdrawal during hangup", ctx do
    owner = self()

    children =
      for _ <- 1..64 do
        {:ok, pid} =
          Task.Supervisor.start_child(Vxpipe.CallEngine.DataRequest.ReceiptTaskSupervisor, fn ->
            monitor = Process.monitor(owner)

            receive do
              :release -> :ok
              {:DOWN, ^monitor, :process, _, _} -> :ok
            end
          end)

        pid
      end

    try do
      stop_process(ctx.writer)
      refute_receive {:persist, _, _, _, _}, 500
    after
      Enum.each(children, &send(&1, :release))
    end

    withdrawn(ctx)
  end

  defp withdrawn(%{pin: pin, digest: digest, receipt: receipt}) do
    assert_receive {:persist, worker, ^pin, ^digest,
                    %{superseded_at: %DateTime{} = time} = final},
                   2_000

    assert final == %{receipt | superseded_at: time}
    send(worker, :ack)
    final
  end

  defp stop_process(pid) do
    monitor = Process.monitor(pid)
    Process.exit(pid, :kill)
    assert_receive {:DOWN, ^monitor, :process, ^pid, :killed}, 1_000
  end
end
