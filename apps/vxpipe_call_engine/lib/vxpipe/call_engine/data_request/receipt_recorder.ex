defmodule Vxpipe.CallEngine.DataRequest.ReceiptRecorder do
  @moduledoc """
  Tracks outstanding committed responses until room acceptance or withdrawal.
  Only the variable writer publishes a receipt. Once the writer exits, any
  still pending response must have lost its recipient. Terminal timestamps
  survive retries, including a lost database acknowledgement.
  """
  use GenServer
  require Logger
  alias Vxpipe.CallEngine.DataRequest.ReceiptTaskSupervisor

  def start_link(_options), do: GenServer.start_link(__MODULE__, %{}, name: __MODULE__)

  def submit({module, options}, pin, digest, receipt) do
    if Code.ensure_loaded?(module) and function_exported?(module, :record, 4) do
      key = {self(), receipt.event_id}
      :ets.insert(__MODULE__, {key, module, options, pin, digest, receipt})
      GenServer.cast(__MODULE__, {:changed, key})
    end
  end

  def submit(_, _, _, _), do: :ok

  @impl true
  def init(state), do: {:ok, state, {:continue, :recover}}

  @impl true
  def handle_continue(:recover, state) do
    state = :ets.foldl(fn job, acc -> changed(acc, elem(job, 0), :live) end, state, __MODULE__)
    {:noreply, state}
  end

  @impl true
  def handle_cast({:changed, key}, state), do: {:noreply, changed(state, key, :live)}

  @impl true
  def handle_info({{:writer, key}, ref, :process, _, _}, state) do
    if Map.get(state, key) == ref,
      do: {:noreply, changed(Map.delete(state, key), key, :lost)},
      else: {:noreply, state}
  end

  def handle_info({{:write, key, delay}, _, :process, _, _}, state) do
    if :ets.member(__MODULE__, key) do
      retry(key, delay)
      {:noreply, state}
    else
      {:noreply, Map.delete(state, key)}
    end
  end

  def handle_info({:retry, key, delay}, state) do
    case :ets.lookup(__MODULE__, key) do
      [job] ->
        start(job, delay)
        {:noreply, state}

      [] ->
        {:noreply, Map.delete(state, key)}
    end
  end

  @impl true
  def format_status(status) do
    Map.merge(status, %{state: :data_receipts, message: :redacted, reason: :redacted, log: []})
  end

  # Recovery can overlap a new cast. Always consult the writer's latest
  # receipt, even when processing an earlier cast or a monitor signal.
  defp changed(state, {writer, _} = key, status) do
    with ref when ref != :writing <- Map.get(state, key),
         [{_, _, _, _, _, receipt} = job] <- :ets.lookup(__MODULE__, key) do
      if is_reference(ref), do: Process.demonitor(ref, [:flush])

      case transition(receipt.queued_at != nil, receipt.superseded_at != nil, status) do
        :watch ->
          Map.put(state, key, :erlang.monitor(:process, writer, tag: {:writer, key}))

        :withdraw ->
          final = put_elem(job, 5, %{receipt | superseded_at: DateTime.utc_now(:microsecond)})
          :ets.insert(__MODULE__, final)
          dispatch(state, final)

        :record ->
          dispatch(state, job)
      end
    else
      _ -> state
    end
  end

  @doc false
  def transition(false, false, :live), do: :watch
  def transition(false, false, :lost), do: :withdraw
  def transition(_, _, _), do: :record

  defp dispatch(state, job) do
    start(job, 100)
    Map.put(state, elem(job, 0), :writing)
  end

  defp start(job, delay) do
    key = elem(job, 0)

    case Task.Supervisor.start_child(ReceiptTaskSupervisor, fn -> record(job) end) do
      {:ok, pid} -> :erlang.monitor(:process, pid, tag: {:write, key, delay})
      _ -> retry(key, delay)
    end
  catch
    :exit, _ -> retry(elem(job, 0), delay)
  end

  defp retry(key, delay) do
    Process.send_after(self(), {:retry, key, min(5_000, delay * 2)}, delay)
  end

  defp record({_, module, options, pin, digest, receipt} = job) do
    case write(module, options, pin, digest, receipt) do
      {:ok, _} ->
        :ets.delete_object(__MODULE__, job)

      {:error, :not_found} ->
        :ets.delete_object(__MODULE__, job)

      {:error, :conflict} ->
        Logger.warning("Data request receipt conflicts with the stored decision")
        :ets.delete_object(__MODULE__, job)

      _ ->
        :retry
    end
  end

  defp write(module, options, pin, digest, receipt) do
    module.record(options, pin, digest, receipt)
  rescue
    _ -> :unavailable
  catch
    _, _ -> :unavailable
  end
end
