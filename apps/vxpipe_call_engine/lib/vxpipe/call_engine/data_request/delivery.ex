defmodule Vxpipe.CallEngine.DataRequest.Delivery do
  @moduledoc """
  One application request, up to three network attempts. Registration and
  payload capture happen once. Each send rechecks the writer and the current
  destination credentials without holding the writer during I/O.
  """
  alias Vxpipe.CallEngine.DataRequest.{Attempt, Payload, Revocation, Webhook}
  alias Vxpipe.CallEngine.ProcessNames

  def run(%Attempt{} = attempt, options \\ []) do
    marker = %{attempt | variables: nil, caller_messages: nil}

    with {writer, _} <- ProcessNames.lookup({:data_request, attempt.id}),
         request = %{writer: writer, marker: marker, options: options},
         {:ok, {module, opts} = source} <- current(request),
         {:ok, facts} <- module.register(opts, attempt),
         {:ok, body} <- Payload.encode(attempt, facts) do
      deliver(Map.merge(request, %{body: body, source: source}), [1_000, 2_000])
    else
      nil -> :stopped
      :stopped -> :stopped
      _ -> :failed
    end
  rescue
    _ -> :failed
  catch
    _, _ -> :failed
  end

  defp current(request) do
    GenServer.call(request.writer, {:data_delivery, request.marker}, 1_000)
  end

  # Called only by the live writer. A handoff does not cancel the original
  # recipient's request. A replaced caller, revoked pin or settlement does.
  def authorize(ledger, %{id: id} = marker) do
    with {:ok, ^marker} <- Map.fetch(ledger.attempts, id),
         :ok <- Revocation.callback(ledger, marker),
         %{lifecycle: %{id: ^id} = life} <- Map.fetch!(ledger.owners, marker.participant_id),
         true <- open?(life.pending, life.wait, remaining(marker) > 0) do
      {:ok, ledger.source}
    else
      _ -> :stopped
    end
  end

  @doc false
  def open?(true, :waiting, true), do: true
  def open?(_, _, _), do: false

  defp deliver(request, delays) do
    with {:ok, _} <- current(request) do
      url = request.marker.binding.destination.url
      timeout = min(5_000, remaining(request.marker))
      options = Keyword.put(request.options, :timeout, timeout)

      case Webhook.post(url, fn -> sign(request) end, request.body, options) do
        :accepted -> :accepted
        :stopped -> :stopped
        :retry -> retry(request, delays)
        _ -> :failed
      end
    end
  end

  defp sign(%{source: {module, opts} = source, marker: marker} = request) do
    pin = marker.binding.destination
    timestamp = Keyword.get(request.options, :timestamp, fn -> System.system_time(:second) end)

    with {:ok, ^source} <- current(request),
         {:ok, headers} <- module.sign(opts, pin, marker.id, request.body, timestamp.()),
         {:ok, ^source} <- current(request) do
      {:ok, headers}
    else
      {:error, :revoked} ->
        stop_revoked(request.writer, pin.id)

      :stopped ->
        :stopped

      _ ->
        :failed
    end
  end

  # The destination has already been revoked by the signing authority.
  # Shutdown during local invalidation cannot turn that into a network failure.
  defp stop_revoked(writer, id) do
    GenServer.call(writer, {:disable_destination, id}, 1_000)
    :stopped
  catch
    :exit, _ -> :stopped
  end

  defp retry(_, []), do: :failed

  defp retry(request, [base | rest]) do
    delay = base + :rand.uniform(div(base, 4) + 1) - 1

    with {:ok, _} <- current(request) do
      if remaining(request.marker) > delay do
        pause = Keyword.get(request.options, :pause, &Process.sleep/1)
        pause.(delay)
        deliver(request, rest)
      else
        :failed
      end
    end
  end

  defp remaining(marker), do: marker.deadline - System.monotonic_time(:millisecond)
end
