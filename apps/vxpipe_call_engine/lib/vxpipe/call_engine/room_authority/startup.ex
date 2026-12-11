defmodule Vxpipe.CallEngine.RoomAuthority.Startup do
  @moduledoc false

  alias Vxpipe.CallEngine.Capability.DeterministicText
  alias Vxpipe.CallEngine.Command.{CreateRoom, JoinParticipant}

  alias Vxpipe.CallEngine.{
    CallLifecycle,
    CallVariables,
    PlanStartup,
    ResolvedCallPlan,
    RoomCapabilitySupervisor,
    TextToSpeechRuntime
  }

  alias Vxpipe.CallEngine.RoomAuthority.{Entry, ParticipantLifecycle, StartupProbe, State}

  alias Vxpipe.CallEngine.RoomAuthority.ParticipantTransfer.Runtime,
    as: ParticipantTransferRuntime

  def mcp_initialization_budget(authority, activation_id, preparer, deadline) do
    GenServer.call(
      authority,
      {:mcp_initialization_budget, activation_id, preparer, deadline},
      1_000
    )
  catch
    :exit, _reason -> {:error, :unavailable}
  end

  def mcp_budget(state, activation, preparer, deadline) do
    case state do
      %{startup_ready?: true, text_capability: %{activation_id: ^activation}} ->
        {:ok, System.monotonic_time(:millisecond) + 5_000, nil}

      _preparing ->
        {:ok, deadline, preparer}
    end
  end

  @spec start_entries(CreateRoom.t() | ResolvedCallPlan.t(), keyword(), State.t()) ::
          {:ok, State.t()} | {:error, :agent_start_failed | :entry_start_failed}
  def start_entries(%CreateRoom{agent: nil}, _options, %State{} = state), do: {:ok, state}

  def start_entries(%CreateRoom{agent: :deterministic_text} = command, _options, %State{} = state) do
    with {:ok, join_command} <-
           JoinParticipant.new(
             tenant_id: command.tenant_id,
             actor_id: command.actor_id,
             room_id: command.room_id,
             participant_id: command.agent_participant_id,
             role: :agent,
             deadline: command.deadline
           ),
         {:ok, participant, state} <- ParticipantLifecycle.start(join_command, state),
         {:ok, module, capability} <-
           start_text_capability(command.agent, participant.participant_id, state) do
      text_capability = %{
        activation_id: nil,
        module: module,
        monitor: Process.monitor(capability),
        participant_id: participant.participant_id,
        pid: capability
      }

      {:ok, %{state | text_capability: text_capability}}
    else
      _error -> {:error, :agent_start_failed}
    end
  end

  def start_entries(%CreateRoom{}, _options, %State{}), do: {:error, :agent_start_failed}

  def start_entries(%ResolvedCallPlan{} = plan, options, %State{} = state) do
    speech_runtime = Keyword.get(options, :speech_runtime, [])
    settings = Application.fetch_env!(:vxpipe_call_engine, Vxpipe.CallEngine.Application)
    deadline = CallLifecycle.readiness_deadline(state.call_lifecycle)

    startup_options = [
      owner: self(),
      mcp_initialization_deadline: deadline,
      call_variables: CallVariables.whereis(state.snapshot.incarnation_id),
      incarnation_id: state.snapshot.incarnation_id,
      agent_runtime:
        settings
        |> Keyword.fetch!(:agent_runtime)
        |> Keyword.put(:startup_lifecycle, state.call_lifecycle),
      agent_request_options: Keyword.get(options, :agent_request_options, []),
      credential_source: Keyword.get(options, :credential_source),
      mcp_integrations: Keyword.get(options, :mcp_integrations),
      opening_audio: Keyword.fetch!(options, :opening_audio),
      outbound_leg_connector: Keyword.get(options, :outbound_leg_connector),
      outgoing_timer:
        Keyword.get(
          Keyword.fetch!(options, :call_lifecycle),
          :timer,
          {Vxpipe.CallEngine.CallLifecycle.ProcessTimer, []}
        ),
      outgoing_clock:
        Keyword.get(Keyword.fetch!(options, :call_lifecycle), :outgoing_clock, fn ->
          System.monotonic_time(:millisecond)
        end),
      remote_mcp_connection_provider: Keyword.get(options, :remote_mcp_connection_provider),
      remote_mcp_protocol_client: Keyword.get(options, :remote_mcp_protocol_client),
      speech_to_text: Keyword.get(speech_runtime, :speech_to_text),
      speech_to_speech: Keyword.get(speech_runtime, :speech_to_speech),
      text_to_speech: Keyword.get(speech_runtime, :text_to_speech)
    ]

    with {:ok, entries} <- PlanStartup.entries(plan),
         {:ok, _caller_snapshot, state} <-
           ParticipantLifecycle.start(entries.caller_command, state),
         {:ok, state} <- start_human_receiver(entries, state),
         {:ok, state} <- Entry.start(plan, state) do
      runtime = %ParticipantTransferRuntime{plan: plan, startup_options: startup_options}

      task =
        Task.Supervisor.async(Vxpipe.CallEngine.ReadinessTaskSupervisor, fn ->
          {:startup_prepared, PlanStartup.entry_speech(plan, entries, startup_options)}
        end)

      {:ok,
       %{
         state
         | participant_transfer_runtime: runtime,
           startup: %{
             task: task,
             opening_task: prepare_opening(plan, startup_options, state, deadline),
             status: :preparing,
             waits: %{},
             readiness: nil,
             release_task: nil,
             ready_graph: nil,
             resources_ready?: false,
             deadline_ms: deadline
           }
       }}
    else
      _error -> {:error, :entry_start_failed}
    end
  end

  defp start_human_receiver(%{receiver: %{kind: :agent}}, state), do: {:ok, state}

  defp start_human_receiver(entries, state) do
    with {:ok, _receiver, state} <- ParticipantLifecycle.start(entries.receiver_command, state),
         do: {:ok, %{state | text_capability_required?: false}}
  end

  defp prepare_opening(
         %{participants: %{"__entry__" => %{opening: %{type: :text}}}} = plan,
         options,
         state,
         deadline
       ) do
    incarnation = state.snapshot.incarnation_id
    owner = Keyword.fetch!(options, :owner)
    {entry, activation_id, _pid} = state.entry_run.binding

    Task.Supervisor.async(Vxpipe.CallEngine.ReadinessTaskSupervisor, fn ->
      result =
        with {:ok, runtime} <- PlanStartup.opening_runtime(plan, options),
             {:ok, voice} <-
               prepare_text_to_speech(
                 %{runtime | activation_id: activation_id},
                 entry.participant_id,
                 incarnation,
                 owner
               ),
             :ok <- StartupProbe.opening_voice(voice.pid, incarnation, deadline) do
          {:ok, voice}
        end

      {:opening_prepared, result}
    end)
  end

  defp prepare_opening(_plan, _options, _incarnation, _deadline), do: nil

  def install(runtimes, state) do
    # Playout can finish while the caller's speech credentials are resolving.
    status = if state.startup.status == :preparing, do: :prepared, else: state.startup.status

    {:ok,
     %{
       state
       | speech_to_text_runtime: runtimes,
         text_capability_required?: false,
         startup: %{state.startup | task: nil, status: status}
     }}
  end

  defp start_text_capability(:deterministic_text, participant_id, state) do
    case RoomCapabilitySupervisor.start_deterministic_text(
           state.snapshot.incarnation_id,
           self(),
           participant_id
         ) do
      {:ok, capability} -> {:ok, DeterministicText, capability}
      {:error, _reason} = error -> error
    end
  end

  @spec prepare_text_to_speech(nil | TextToSpeechRuntime.t(), String.t(), State.t()) ::
          {:ok, nil | map()} | {:error, :text_to_speech_start_failed}
  def prepare_text_to_speech(nil, _participant_id, %State{}), do: {:ok, nil}

  def prepare_text_to_speech(
        %TextToSpeechRuntime{} = runtime,
        participant_id,
        %State{} = state
      ) do
    prepare_text_to_speech(
      runtime,
      participant_id,
      state.snapshot.incarnation_id,
      self()
    )
  end

  @spec prepare_text_to_speech(
          nil | TextToSpeechRuntime.t(),
          String.t(),
          String.t(),
          pid()
        ) :: {:ok, nil | map()} | {:error, :text_to_speech_start_failed}
  def prepare_text_to_speech(nil, _participant_id, incarnation_id, owner)
      when is_binary(incarnation_id) and is_pid(owner),
      do: {:ok, nil}

  def prepare_text_to_speech(
        %TextToSpeechRuntime{} = runtime,
        participant_id,
        incarnation_id,
        owner
      )
      when is_binary(incarnation_id) and is_pid(owner) do
    format = Vxpipe.CallEngine.Media.RoomFormat.for_incarnation(incarnation_id)

    case RoomCapabilitySupervisor.start_text_to_speech(
           incarnation_id,
           owner,
           participant_id,
           runtime.provider,
           runtime.provider_private,
           runtime.maximum_requests,
           text_to_speech_usage(runtime, participant_id),
           format
         ) do
      {:ok, capability} ->
        text_to_speech_capability = %{
          activation_id: usage_activation(runtime, participant_id),
          asset_cache_identity: Map.put(runtime.asset_cache_identity, "room_format", format),
          monitor: nil,
          participant_id: participant_id,
          pid: capability
        }

        {:ok, text_to_speech_capability}

      {:error, _reason} ->
        {:error, :text_to_speech_start_failed}
    end
  end

  @spec discard_text_to_speech(nil | map(), State.t()) :: :ok | {:error, term()}
  def discard_text_to_speech(nil, %State{}), do: :ok

  def discard_text_to_speech(capability, %State{} = state) when is_map(capability) do
    if is_reference(capability.monitor), do: Process.demonitor(capability.monitor, [:flush])

    RoomCapabilitySupervisor.stop_capability(
      state.snapshot.incarnation_id,
      capability.pid
    )
  end

  @spec activate_text_to_speech(nil | map()) :: nil | map()
  def activate_text_to_speech(nil), do: nil

  def activate_text_to_speech(capability) when is_map(capability) do
    %{capability | monitor: Process.monitor(capability.pid)}
  end

  defp text_to_speech_usage(runtime, participant_id) do
    [
      call_id: runtime.call_id,
      activation_id: usage_activation(runtime, participant_id),
      provider: runtime.usage_provider
    ]
  end

  defp usage_activation(runtime, participant_id) do
    if runtime.participant_id == participant_id, do: runtime.activation_id, else: nil
  end
end
