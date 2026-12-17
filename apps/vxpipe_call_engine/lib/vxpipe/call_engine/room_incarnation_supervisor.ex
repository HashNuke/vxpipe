defmodule Vxpipe.CallEngine.RoomIncarnationSupervisor do
  @moduledoc false

  use Supervisor

  alias Vxpipe.CallEngine.{
    CallVariables,
    CallLifecycle,
    LiveInspection.Buffer,
    ResolvedCallPlan,
    RoomAuthority,
    RoomCapabilitySupervisor,
    RoomMixer,
    TranscriptRouter,
    RoomTransferSupervisor,
    RoomParticipantSupervisor
  }

  alias Vxpipe.CallEngine.MediaPolicy.Authority, as: MediaPolicyAuthority
  alias Vxpipe.CallEngine.RoomIncarnationSupervisor.RecordingChildren

  def start_link({options, diagnostic_children}) do
    identity = Keyword.get(options, :plan) || Keyword.fetch!(options, :command)
    incarnation = Keyword.fetch!(options, :incarnation_id)

    Supervisor.start_link(__MODULE__, {options, diagnostic_children},
      name: via(identity.tenant_id, identity.room_id, incarnation)
    )
  end

  def monitor(tenant_id, room_id, incarnation_id) do
    case GenServer.whereis(via(tenant_id, room_id, incarnation_id)) do
      pid when is_pid(pid) -> {:ok, Process.monitor(pid)}
      nil -> {:error, :room_unavailable}
    end
  end

  defp via(tenant_id, room_id, incarnation_id) do
    Vxpipe.CallEngine.ProcessNames.name({:room_incarnation, tenant_id, room_id, incarnation_id})
  end

  def child_spec(options) do
    %{
      id: {__MODULE__, Keyword.fetch!(options, :incarnation_id)},
      start: {__MODULE__, :start_link, [{options, diagnostic_child(options)}]},
      restart: :temporary,
      shutdown: :infinity,
      type: :supervisor
    }
  end

  @impl true
  def init({options, diagnostic_children}) do
    _ =
      Vxpipe.CallEngine.AudioQuality.register(
        options[:plan],
        options[:incarnation_id],
        options[:archive_handoff]
      )

    {options, recording_children} = RecordingChildren.prepare(options)
    participant_supervisor = {RoomParticipantSupervisor, options}
    capability_supervisor = {RoomCapabilitySupervisor, options}
    transfer_supervisor = {RoomTransferSupervisor, options}

    authority = %{
      id: RoomAuthority,
      start: {RoomAuthority, :start_link, [options]},
      restart: :temporary,
      significant: true
    }

    children =
      [participant_supervisor, capability_supervisor, transfer_supervisor] ++
        dial_child(options) ++
        live_inspection_child(options) ++
        call_variables_child(options) ++
        call_lifecycle_child(options) ++
        media_policy_child(options) ++
        transcript_router_child(options) ++
        room_mixer_child(options) ++
        [authority] ++ diagnostic_children ++ recording_children

    Supervisor.init(children,
      strategy: :one_for_one,
      auto_shutdown: :any_significant
    )
  end

  defp diagnostic_child(options) do
    case Keyword.get(options, :plan) do
      %ResolvedCallPlan{} = plan ->
        identity = %{
          tenant_id: plan.tenant_id,
          room_id: plan.room_id,
          incarnation_id: Keyword.fetch!(options, :incarnation_id)
        }

        room = Vxpipe.CallEngine.ProcessNames.name({plan.tenant_id, plan.room_id})
        settings = Keyword.get(options, :diagnostics, [])

        [
          {Vxpipe.CallEngine.Diagnostics.RoomSupervisor,
           Vxpipe.CallEngine.Diagnostics.RoomSupervisor.options(identity, room, settings)}
        ]

      nil ->
        []
    end
  end

  defp dial_child(options) do
    case Keyword.get(options, :plan) do
      %ResolvedCallPlan{direction: :outgoing} -> [{Vxpipe.CallEngine.RoomDialSupervisor, options}]
      _incoming -> []
    end
  end

  defp call_variables_child(options) do
    case Keyword.get(options, :plan) do
      %ResolvedCallPlan{} -> [{CallVariables, options}]
      nil -> []
    end
  end

  defp call_lifecycle_child(options) do
    case Keyword.get(options, :plan) do
      %ResolvedCallPlan{} -> [{CallLifecycle, options}]
      nil -> []
    end
  end

  defp media_policy_child(options) do
    case Keyword.get(options, :plan) do
      %ResolvedCallPlan{} ->
        # RoomAuthority observes policy loss and records a pending transfer's
        # terminal result before its own significant exit closes the room.
        [Supervisor.child_spec({MediaPolicyAuthority, options}, significant: false)]

      nil ->
        []
    end
  end

  defp room_mixer_child(options) do
    case Keyword.get(options, :plan) do
      %ResolvedCallPlan{} = plan ->
        mixer_options =
          options
          |> Keyword.fetch!(:room_mixer)
          |> Keyword.merge(
            tenant_id: plan.tenant_id,
            room_id: plan.room_id,
            awaiting_opening_audio: true,
            incarnation_id: Keyword.fetch!(options, :incarnation_id)
          )

        child = Supervisor.child_spec({RoomMixer, mixer_options}, [])
        [Map.put(child, :significant, true)]

      nil ->
        []
    end
  end

  defp transcript_router_child(options) do
    case Keyword.get(options, :plan) do
      %ResolvedCallPlan{} = plan ->
        router_options =
          options
          |> Keyword.fetch!(:transcript_router)
          |> Keyword.merge(
            tenant_id: plan.tenant_id,
            room_id: plan.room_id,
            incarnation_id: Keyword.fetch!(options, :incarnation_id)
          )

        child =
          Supervisor.child_spec(
            {TranscriptRouter, router_options},
            []
          )

        [Map.put(child, :significant, true)]

      nil ->
        []
    end
  end

  defp live_inspection_child(options) do
    case Keyword.get(options, :plan) do
      %ResolvedCallPlan{} = plan ->
        settings = Keyword.fetch!(options, :live_inspection)

        identity = %{
          tenant_id: plan.tenant_id,
          call_id: plan.call_id,
          room_id: plan.room_id,
          incarnation_id: Keyword.fetch!(options, :incarnation_id)
        }

        [
          {Buffer,
           identity: identity,
           maximum_pending_records: Keyword.fetch!(settings, :maximum_pending_records),
           maximum_retained_records: Keyword.fetch!(settings, :maximum_retained_records)}
        ]

      nil ->
        []
    end
  end
end
