defmodule Vxpipe.CallEngine.DataRequest.ReceiptSupervisor do
  @moduledoc """
  Keeps outstanding receipt metadata across recorder and worker restarts.
  The room writer publishes directly into this node-local table so a recorder
  restart cannot drop a queue acknowledgement racing the end of the call.
  """
  use Supervisor
  alias Vxpipe.CallEngine.DataRequest.{ReceiptRecorder, ReceiptTaskSupervisor}

  def start_link(_), do: Supervisor.start_link(__MODULE__, [], name: __MODULE__)

  @impl true
  def init([]) do
    :ets.new(ReceiptRecorder, [:named_table, :public, :set, write_concurrency: true])

    Supervisor.init(
      [{Task.Supervisor, name: ReceiptTaskSupervisor, max_children: 64}, ReceiptRecorder],
      strategy: :one_for_one
    )
  end
end
