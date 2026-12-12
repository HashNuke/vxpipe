defmodule Vxpipe.CallEngine.RoomCapabilitySupervisor do
  @moduledoc false

  use DynamicSupervisor

  alias Vxpipe.CallEngine.Capability.DeterministicText

  def start_link(options) do
    incarnation_id = Keyword.fetch!(options, :incarnation_id)
    DynamicSupervisor.start_link(__MODULE__, :ok, name: via(incarnation_id))
  end

  def child_spec(options) do
    %{
      id: {__MODULE__, Keyword.fetch!(options, :incarnation_id)},
      start: {__MODULE__, :start_link, [options]},
      type: :supervisor
    }
  end

  @impl true
  def init(:ok), do: DynamicSupervisor.init(strategy: :one_for_one)

  def start_guardrail_checks(options, admission_owner) do
    incarnation = Keyword.fetch!(options, :incarnation_id)
    tasks = Vxpipe.CallEngine.ProcessNames.name({:guardrail_requests, incarnation})

    # All guarded activations in this room share the transport supervisor.
    # It is created on demand and stops together with the room.
    with :ok <- ensure_guardrail_tasks(incarnation, tasks) do
      settings =
        Keyword.merge(options, request_supervisor: tasks, admission_owner: admission_owner)

      child =
        Supervisor.child_spec({Vxpipe.CallEngine.Guardrails.Participant, settings},
          restart: :temporary
        )

      DynamicSupervisor.start_child(via(incarnation), child)
    end
  end

  defp ensure_guardrail_tasks(incarnation, tasks) do
    case DynamicSupervisor.start_child(via(incarnation), {Task.Supervisor, name: tasks}) do
      {:ok, _pid} -> :ok
      {:error, {:already_started, _pid}} -> :ok
      {:error, _reason} = error -> error
    end
  end

  def start_deterministic_text(incarnation_id, room_authority, participant_id) do
    options = [room_authority: room_authority, participant_id: participant_id]
    DynamicSupervisor.start_child(via(incarnation_id), {DeterministicText, options})
  end

  def start_wait_audio(incarnation_id, options) when is_list(options) do
    options = Keyword.put(options, :incarnation_id, incarnation_id)

    DynamicSupervisor.start_child(
      via(incarnation_id),
      {Vxpipe.CallEngine.WaitSounds.Player, options}
    )
  end

  def start_readiness(incarnation_id, options) when is_list(options) do
    options = Keyword.put(options, :incarnation_id, incarnation_id)

    DynamicSupervisor.start_child(
      via(incarnation_id),
      {Vxpipe.CallEngine.Readiness.Collector, options}
    )
  end

  def stop_capability(incarnation_id, capability) do
    DynamicSupervisor.terminate_child(via(incarnation_id), capability)
  end

  defp via(incarnation_id) do
    Vxpipe.CallEngine.ProcessNames.name({:capability_supervisor, incarnation_id})
  end
end
