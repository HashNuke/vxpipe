defmodule Vxpipe.CallEngine.DataRequest.Dispatch do
  @moduledoc """
  One temporary worker reserves delivery capacity before asking the room for
  an attempt. An accepted request outlives the tool and agent activation.
  The room monitors the worker from admission until its terminal outcome.
  """
  use GenServer, restart: :temporary

  alias Vxpipe.CallEngine.DataRequest.Delivery
  alias Vxpipe.CallEngine.Guardrails.Deadline
  alias Vxpipe.CallEngine.RoomAuthority.DataWait
  alias Vxpipe.CallEngine.Tool.{Context, DataRequest}

  @supervisor Vxpipe.CallEngine.DataRequest.DeliverySupervisor
  @admission_ms 4_500

  def supervisor do
    {DynamicSupervisor, strategy: :one_for_one, name: @supervisor, max_children: 64}
  end

  def reserve_retry do
    deadline = System.monotonic_time(:millisecond) + @admission_ms

    case DynamicSupervisor.start_child(@supervisor, {__MODULE__, deadline}) do
      {:ok, pid} -> {:ok, pid, deadline - 10}
      _ -> {:error, :unavailable}
    end
  catch
    :exit, _ -> {:error, :unavailable}
  end

  def retry_result(worker, result), do: GenServer.cast(worker, {:retry, result})

  def request(%Context{} = context, supervisor \\ @supervisor) do
    deadline = Deadline.evaluation(context.deadline_ms, @admission_ms)

    with true <- Deadline.open?(deadline),
         {:ok, worker} <- DynamicSupervisor.start_child(supervisor, {__MODULE__, deadline}) do
      budget = max(1, deadline - System.monotonic_time(:millisecond))
      GenServer.call(worker, %{context | deadline_ms: deadline}, budget)
    else
      {:error, :max_children} ->
        # A saturated queue can never start a fresh request, but the
        # writer can still replay a receipt or suppress a duplicate.
        case DataWait.request(%{context | deadline_ms: deadline}, :overloaded) do
          {:ok, status} -> {:ok, DataRequest.result(status)}
          {:error, _} = error -> error
        end

      _ ->
        {:error, :unavailable}
    end
  catch
    :exit, _ -> {:error, :unavailable}
  end

  def start_link(deadline), do: GenServer.start_link(__MODULE__, deadline)

  @impl true
  def init(deadline) do
    case deadline - System.monotonic_time(:millisecond) do
      remaining when remaining > 0 -> {:ok, nil, remaining}
      _ -> :ignore
    end
  end

  @impl true
  def handle_info(:timeout, nil), do: {:stop, :normal, nil}

  @impl true
  def handle_cast({:retry, :cancel}, nil), do: {:stop, :normal, nil}

  def handle_cast({:retry, {:dispatch, attempt}}, nil),
    do: {:noreply, attempt, {:continue, :deliver}}

  @impl true
  def handle_call(%Context{} = context, _from, nil) do
    case DataWait.request(context, :reserved) do
      {:dispatch, attempt} ->
        {:reply, {:ok, DataRequest.result(attempt)}, attempt, {:continue, :deliver}}

      {:ok, status} ->
        {:stop, :normal, {:ok, DataRequest.result(status)}, nil}

      {:error, _} = error ->
        # If the room accepted just before a lost reply, its monitor
        # must still resolve the wait as a delivery failure.
        {:stop, {:shutdown, :not_admitted}, error, nil}
    end
  end

  @impl true
  def handle_continue(:deliver, attempt) do
    options =
      Application.fetch_env!(:vxpipe_call_engine, Vxpipe.CallEngine.Application)
      |> Keyword.get(:data_request_webhook, [])
      |> Keyword.take([:transport, :resolver])

    {:stop, exit_reason(Delivery.run(attempt, options)), nil}
  end

  @doc false
  def exit_reason(:accepted), do: :normal
  def exit_reason(:stopped), do: :normal
  def exit_reason(_), do: {:shutdown, :delivery_failed}

  @impl true
  def format_status(status) do
    Map.merge(status, %{state: :data_request, message: :redacted, reason: :redacted, log: []})
  end
end
