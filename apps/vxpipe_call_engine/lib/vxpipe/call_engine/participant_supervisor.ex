defmodule Vxpipe.CallEngine.ParticipantSupervisor do
  @moduledoc false

  use Supervisor

  alias Vxpipe.CallEngine.AgentActivationSupervisor
  alias Vxpipe.CallEngine.Entry.CapabilitySupervisor, as: EntryCapabilitySupervisor
  alias Vxpipe.CallEngine.ProcessNames

  def start_link(options) do
    snapshot = Keyword.fetch!(options, :snapshot)
    generation = Keyword.fetch!(options, :generation)

    Supervisor.start_link(__MODULE__, options, name: ref(snapshot, generation))
  end

  def child_spec(options) do
    snapshot = Keyword.fetch!(options, :snapshot)
    options = Keyword.put_new_lazy(options, :generation, &new_generation/0)

    %{
      id: {__MODULE__, snapshot.participant_id},
      start: {__MODULE__, :start_link, [options]},
      restart: :temporary,
      shutdown: :infinity,
      type: :supervisor
    }
  end

  @typedoc "A generation-qualified name for one participant incarnation."
  @type ref :: {:via, module(), {:participant, String.t(), String.t(), String.t(), pos_integer()}}

  @spec new_generation() :: pos_integer()
  def new_generation, do: System.unique_integer([:positive, :monotonic])

  @spec ref(map(), pos_integer()) :: ref()
  def ref(snapshot, generation) do
    ProcessNames.name(
      {:participant, snapshot.tenant_id, snapshot.room_id, snapshot.participant_id, generation}
    )
  end

  @doc "The participant's capability supervisor name for the same generation."
  def capabilities(nil), do: nil

  def capabilities(ref) do
    {:participant, tenant_id, room_id, participant_id, generation} = ProcessNames.key(ref)

    ProcessNames.name({:participant_capabilities, tenant_id, room_id, participant_id, generation})
  end

  @doc "The tenant and room scope encoded in a participant reference."
  def scope(ref) do
    {:participant, tenant_id, room_id, _participant_id, _generation} = ProcessNames.key(ref)
    {tenant_id, room_id}
  end

  @doc "The current committed-or-prepared holder of a participant ID."
  @spec lookup(String.t(), String.t(), String.t()) :: {:ok, ref(), map()} | :error
  def lookup(tenant_id, room_id, participant_id) do
    case ProcessNames.lookup(slot(tenant_id, room_id, participant_id)) do
      {_pid, {generation, snapshot}} -> {:ok, ref(snapshot, generation), snapshot}
      nil -> :error
    end
  end

  @spec registered?(String.t(), String.t(), String.t(), ref() | nil) :: boolean()
  def registered?(tenant_id, room_id, participant_id, ref)
      when is_binary(tenant_id) and is_binary(room_id) and is_binary(participant_id) do
    with {:via, _adapter, {:participant, ^tenant_id, ^room_id, ^participant_id, generation}} <-
           ref,
         {pid, {^generation, _snapshot}} <-
           ProcessNames.lookup(slot(tenant_id, room_id, participant_id)) do
      Process.alive?(pid)
    else
      _missing_or_replaced -> false
    end
  end

  @impl true
  def init(options) do
    snapshot = Keyword.fetch!(options, :snapshot)
    generation = Keyword.fetch!(options, :generation)

    # One participant ID has one holder. The value lets readers check that the
    # holder is the generation they were authorized against.
    case ProcessNames.register(
           slot(snapshot.tenant_id, snapshot.room_id, snapshot.participant_id),
           {generation, snapshot}
         ) do
      :ok -> init_children(options, ref(snapshot, generation))
      {:error, {:already_registered, pid}} -> {:stop, {:already_started, pid}}
    end
  end

  defp init_children(options, ref) do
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

    capabilities = {Vxpipe.CallEngine.ParticipantCapabilitySupervisor, ref}

    Supervisor.init(children ++ [capabilities],
      strategy: :one_for_one,
      auto_shutdown: :any_significant
    )
  end

  defp slot(tenant_id, room_id, participant_id),
    do: {:participant_supervisor, tenant_id, room_id, participant_id}
end
