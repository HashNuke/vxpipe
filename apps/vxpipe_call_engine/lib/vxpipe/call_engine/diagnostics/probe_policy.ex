defmodule Vxpipe.CallEngine.Diagnostics.ProbePolicy do
  @moduledoc "Gate each observation on the committed caller and single active peer."
  alias Vxpipe.CallEngine.Diagnostics.ProbeRegistry
  alias Vxpipe.CallEngine.MediaPolicy.Effective

  @pending 0
  @sealed -1
  @revoked -2

  def prepare(%{diagnostic: true} = plan) do
    with %{participant_id: caller, kind: :human} <- Map.get(plan.participants, plan.entry_caller),
         %{participant_id: agent, kind: :agent} <- Map.get(plan.participants, plan.entry_receiver) do
      %{
        scope: %{
          tenant_key: plan.tenant_id,
          call_id: plan.call_id,
          room_id: plan.room_id,
          participant_id: caller,
          agent_id: agent
        },
        agents: for({_, %{kind: :agent, participant_id: id}} <- plan.participants, do: id),
        opening:
          for({"__entry__", %{kind: :entry, participant_id: id}} <- plan.participants, do: id),
        transport: plan.transport,
        recording: plan.media_policy.record_audio == true,
        worker: nil
      }
    else
      _ -> nil
    end
  end

  def prepare(_), do: nil

  def watch(
        %{scope: scope, worker: nil} = policy,
        worker,
        %{recording: recording, incarnation_id: incarnation} = grant,
        snapshot
      )
      when is_boolean(recording) do
    agents = Map.get(grant, :agent_ids, [scope.agent_id])

    with true <- Map.take(grant, Map.keys(scope)) == scope,
         true <- allowed_agents?(policy, agents),
         true <- valid_connection?(policy.transport, Map.get(grant, :connection_id)),
         true <- not recording or (policy.recording and snapshot.effective.record_audio) do
      peers = policy.opening ++ agents
      gate = %{signal: :atomics.new(1, signed: true), peers: List.to_tuple(peers)}

      watcher = %{
        worker: worker,
        scope: scope,
        recording: recording,
        gate: gate,
        incarnation: incarnation,
        peers: peers
      }

      case permission(watcher, snapshot) do
        :deny ->
          :error

        permission ->
          activate(watcher, snapshot, permission)
          {:ok, watcher}
      end
    else
      _ -> :error
    end
  end

  def watch(_, _, _, _), do: :error

  defp valid_connection?(:web, nil), do: true
  defp valid_connection?(:telephony, id), do: is_binary(id) and byte_size(id) in 1..128
  defp valid_connection?(_, _), do: false

  defp allowed_agents?(policy, agents) do
    is_list(agents) and policy.scope.agent_id in agents and
      length(agents) <= length(policy.agents) and Enum.all?(agents, &(&1 in policy.agents))
  end

  # Close before the barrier. A failed barrier can never expose audio.
  def restrict(%{worker: pid} = watcher, snapshot) when is_pid(pid) do
    if permission(watcher, snapshot) == :deny do
      revoke(watcher.gate)
      purge(watcher)
    else
      transition(watcher.gate, @pending)
    end
  end

  def restrict(_, _), do: :ok

  defp purge(%{worker: pid, gate: gate, incarnation: id}) do
    case Registry.lookup(ProbeRegistry, id) do
      [{^pid, %{gate: ^gate}}] -> Process.exit(pid, :kill)
      _ -> send(pid, :probe_revoked)
    end
  rescue
    ArgumentError -> send(pid, :probe_revoked)
  end

  def commit(%{worker: pid} = watcher, snapshot) when is_pid(pid),
    do: activate(watcher, snapshot, permission(watcher, snapshot))

  def commit(_, _), do: :ok

  defp activate(watcher, snapshot, {:allow, peer}) do
    index = Enum.find_index(watcher.peers, &(&1 == peer))
    interval = 1 + index + length(watcher.peers) * snapshot.revision
    :atomics.compare_exchange(watcher.gate.signal, 1, @pending, interval)
    :ok
  end

  defp activate(_, _, _), do: :ok

  defp permission(%{scope: scope, recording: recording, peers: peers}, snapshot) do
    caller = scope.participant_id
    policy = snapshot.effective
    present = snapshot.present_participant_ids
    others = MapSet.delete(present, caller)

    cond do
      recording and not policy.record_audio -> :deny
      not MapSet.subset?(others, MapSet.new(peers)) -> :deny
      not MapSet.member?(present, caller) or MapSet.size(others) != 1 -> :pending
      true -> routes(policy, caller, Enum.at(others, 0))
    end
  end

  defp routes(policy, caller, peer) do
    if Effective.audio_route_permitted?(policy, caller, peer) and
         Effective.audio_route_permitted?(policy, peer, caller), do: {:allow, peer}, else: :deny
  end

  # One atomic value couples the revision and peer, even if a transfer
  # commits between two packet offers. Negative states are irreversible.
  def interval(gate), do: :atomics.get(gate.signal, 1)
  def epoch(gate, interval), do: div(interval - 1, tuple_size(gate.peers))
  def peer(gate, interval), do: elem(gate.peers, rem(interval - 1, tuple_size(gate.peers)))
  def readable?(gate), do: interval(gate) != @revoked
  def seal(gate), do: transition(gate, @sealed)
  def revoke(gate), do: :atomics.put(gate.signal, 1, @revoked)

  defp transition(gate, next) do
    current = interval(gate)

    if current >= 0 and :atomics.compare_exchange(gate.signal, 1, current, next) != :ok,
      do: transition(gate, next)
  end
end
