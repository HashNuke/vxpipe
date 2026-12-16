defmodule Vxpipe.CallEngine.DataRequest.ReceiptRecorder do
  @moduledoc """
  Persists queue transitions independently of the HTTP response and the room
  mailbox. Replays can reconcile the same receipt during a storage outage.
  """
  require Logger
  @supervisor Vxpipe.CallEngine.DataRequest.ReceiptSupervisor

  def child_spec, do: {Task.Supervisor, name: @supervisor, max_children: 64}

  def submit({module, options}, pin, digest, receipt) do
    if Code.ensure_loaded?(module) and function_exported?(module, :record, 4) do
      start({module, options, pin, digest, receipt}, 3)
    end
  end

  def submit(_, _, _, _), do: :ok

  def start(job, remaining) do
    case Task.Supervisor.start_child(@supervisor, fn -> record(job, [100, 500, 1500]) end) do
      {:ok, _} -> :ok
      _ -> retry(job, remaining)
    end
  catch
    :exit, _ -> retry(job, remaining)
  end

  defp retry(_, 0), do: Logger.warning("Data request receipt worker unavailable")

  defp retry(job, remaining) do
    Process.send_after(self(), {:retry_data_receipt, job, remaining - 1}, 100)
    :ok
  end

  defp record(job, delays) do
    case write(job) do
      {:ok, _} ->
        :ok

      {:error, :not_found} ->
        :ok

      _ when delays == [] ->
        Logger.warning("Could not persist data request delivery receipt")

      _ ->
        [delay | rest] = delays

        receive do
        after
          delay -> record(job, rest)
        end
    end
  end

  defp write({module, options, pin, digest, receipt}) do
    module.record(options, pin, digest, receipt)
  rescue
    _ -> :unavailable
  catch
    _, _ -> :unavailable
  end
end
