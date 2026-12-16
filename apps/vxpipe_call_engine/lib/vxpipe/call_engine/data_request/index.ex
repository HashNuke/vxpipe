defmodule Vxpipe.CallEngine.DataRequest.Index do
  @moduledoc """
  Routes response IDs to the original live incarnation. The variable writer owns
  each registration through settlement and across transfers until room teardown.
  """
  alias Vxpipe.CallEngine.ProcessNames

  def register(id), do: ProcessNames.register({:data_request, id}, nil)

  def lookup(destination, id) do
    case ProcessNames.lookup({:data_request, id}) do
      {writer, _} -> GenServer.call(writer, {:data_request_target, destination, id}, 1_000)
      nil -> {:error, :not_found}
    end
  catch
    :exit, {:noproc, _} -> {:error, :not_found}
    :exit, _ -> {:error, :unavailable}
  end

  def target(state, destination, id) do
    case Map.fetch(state.requests.attempts, id) do
      {:ok, attempt} ->
        route =
          Map.take(attempt, [
            :tenant_id,
            :call_id,
            :room_id,
            :incarnation_id,
            :participant_key,
            :participant_id,
            :activation_id
          ])

        with {:ok, _} <- resolve(attempt.binding.destination === destination, route),
             :ok <- Vxpipe.CallEngine.DataRequest.Revocation.callback(state.requests, attempt) do
          case Map.fetch(state.requests.receipts, {:data_request, destination.id, id}) do
            {:ok, reservation} -> {:ok, route, reservation}
            :error -> {:ok, route}
          end
        end

      _ ->
        {:error, :not_found}
    end
  end

  @doc false
  def resolve(true, route), do: {:ok, route}
  def resolve(false, _), do: {:error, :not_found}
end
