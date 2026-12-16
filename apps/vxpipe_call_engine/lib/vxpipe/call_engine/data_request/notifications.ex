defmodule Vxpipe.CallEngine.DataRequest.Notifications do
  @moduledoc "Keeps pending delivery and the replayable response receipt in sync."

  def withdraw(state, predicate) do
    Enum.reduce(state.requests.pending, state, fn {id, {_, event}}, acc ->
      if predicate.(event), do: settle(acc, id, :superseded_at), else: acc
    end)
  end

  def settle(state, id, result) when result in [:queued_at, :superseded_at] do
    case pop_in(state.requests.pending[id]) do
      {nil, state} ->
        state

      {{nil, _}, state} ->
        state

      {{key, _}, state} ->
        update_in(state.requests.receipts[key], fn {digest, receipt} ->
          {digest, Map.replace!(receipt, result, DateTime.utc_now(:microsecond))}
        end)
    end
  end
end
