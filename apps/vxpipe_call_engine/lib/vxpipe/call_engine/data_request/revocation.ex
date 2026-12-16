defmodule Vxpipe.CallEngine.DataRequest.Revocation do
  @moduledoc "Retires decisions when their caller attachment or destination authority changes."
  alias Vxpipe.CallEngine.DataRequest.Decisions
  @registry Vxpipe.CallEngine.DataDestinationRegistry

  def subscribe(ledger) do
    ids = for {_, owner} <- ledger.owners, uniq: true, do: owner.binding.destination

    Enum.each(ids, fn pin ->
      {:ok, _} = Registry.register(@registry, {pin.tenant, pin.id}, nil)
    end)
  end

  def revoke(tenant, id) do
    @registry
    |> Registry.lookup({tenant, id})
    |> Task.async_stream(fn {server, _} -> disable(server, id) end,
      timeout: 5_500,
      on_timeout: :kill_task,
      max_concurrency: 16
    )
    |> Enum.reduce(:ok, fn
      {:ok, :ok}, acc -> acc
      _, _ -> {:error, :unavailable}
    end)
  end

  defp disable(server, id) do
    GenServer.call(server, {:disable_destination, id}, 5_000)
  catch
    :exit, {:noproc, _} -> :ok
    :exit, _ -> {:error, :unavailable}
  end

  def disable_destination(state, id) do
    if MapSet.member?(state.requests.revoked, id) do
      state
    else
      next = update_in(state.requests.revoked, &MapSet.put(&1, id))
      retire(next, fn owner -> owner.binding.destination.id == id end)
    end
  end

  def connection(state, participant, event, id, attachment) do
    ledger = state.requests
    binding = {id, attachment}

    cond do
      participant != ledger.caller_id -> state
      event == :attach and ledger.connection != binding -> replace(state, binding)
      event == :detach and ledger.connection == binding -> replace(state, nil)
      true -> state
    end
  end

  defp replace(state, binding) do
    next = if state.requests.connection, do: retire(state, fn _ -> true end), else: state
    put_in(next.requests.connection, binding)
  end

  defp retire(state, predicate) do
    pending =
      Map.reject(state.requests.pending, fn {_, {_, event}} ->
        case Map.fetch(state.requests.attempts, event.request_id) do
          {:ok, attempt} -> predicate.(Map.fetch!(state.requests.owners, attempt.participant_id))
          :error -> false
        end
      end)

    next = put_in(state.requests.pending, pending)
    Decisions.invalidate(next, predicate)
  end

  def callback(ledger, attempt) do
    status(
      MapSet.member?(ledger.revoked, attempt.binding.destination.id),
      ledger.connection == attempt.connection
    )
  end

  @doc false
  def status(true, _), do: {:error, :forbidden}
  def status(false, false), do: {:error, :expired}
  def status(false, true), do: :ok
end
