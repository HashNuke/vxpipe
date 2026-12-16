defmodule Vxpipe.CallEngine.Media.DataGate do
  @moduledoc """
  Fences caller media captured while the agent is waiting on a lookup.
  Keep a separate cutoff so releasing a wait can never open a transfer
  or policy hold. Captured frames use the ingress monotonic clock.
  """
  defstruct [:id, :cutoff]

  def change(gate, id, :begin, _now), do: %{gate | id: id}
  def change(%{id: id} = gate, id, :end, now), do: %{gate | id: nil, cutoff: now}
  def change(gate, _, _, _), do: gate

  def held?(%{id: id}, _) when not is_nil(id), do: true
  def held?(%{cutoff: nil}, _), do: false
  def held?(%{cutoff: cutoff}, captured), do: captured <= cutoff
end
