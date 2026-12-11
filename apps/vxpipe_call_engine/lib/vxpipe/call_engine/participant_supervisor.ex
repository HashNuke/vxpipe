defmodule Vxpipe.CallEngine.ParticipantSupervisor do
  @moduledoc false

  use Supervisor

  alias Vxpipe.CallEngine.AgentActivationSupervisor
  alias Vxpipe.CallEngine.Entry.CapabilitySupervisor, as: EntryCapabilitySupervisor

  def start_link(options) do
    snapshot = Keyword.fetch!(options, :snapshot)

    Supervisor.start_link(__MODULE__, options, name: via(snapshot))
  end

  def child_spec(options) do
    snapshot = Keyword.fetch!(options, :snapshot)

    %{
      id: {__MODULE__, snapshot.participant_id},
      start: {__MODULE__, :start_link, [options]},
      restart: :temporary,
      shutdown: :infinity,
      type: :supervisor
    }
  end

  @spec registered?(String.t(), String.t(), String.t(), pid()) :: boolean()
  def registered?(tenant_id, room_id, participant_id, participant_supervisor)
      when is_binary(tenant_id) and is_binary(room_id) and is_binary(participant_id) and
             is_pid(participant_supervisor) do
    case Registry.lookup(
           Vxpipe.CallEngine.RoomRegistry,
           {:participant_supervisor, tenant_id, room_id, participant_id}
         ) do
      [{^participant_supervisor, _value}] -> Process.alive?(participant_supervisor)
      _missing_or_replaced -> false
    end
  end

  @impl true
  def init(options) do
    children =
      case {Keyword.get(options, :agent_activation), Keyword.get(options, :entry_run)} do
        {nil, nil} ->
          []

        {nil, entry_run} ->
          {_participant_id, activation_id} = entry_run

          [
            Supervisor.child_spec({EntryCapabilitySupervisor, activation_id: activation_id},
              significant: true,
              restart: :temporary
            ),
            Supervisor.child_spec({Vxpipe.CallEngine.RoomAuthority.Entry, entry_run},
              restart: :temporary,
              significant: true
            )
          ]

        {activation_options, nil} when is_list(activation_options) ->
          activation =
            Supervisor.child_spec(
              {AgentActivationSupervisor, activation_options},
              id: :agent_activation,
              restart: :temporary,
              significant: true
            )

          [activation]
      end

    Supervisor.init(children,
      strategy: :one_for_one,
      auto_shutdown: :any_significant
    )
  end

  defp via(snapshot) do
    key = {:participant_supervisor, snapshot.tenant_id, snapshot.room_id, snapshot.participant_id}
    {:via, Registry, {Vxpipe.CallEngine.RoomRegistry, key, snapshot}}
  end
end
