defmodule Vxpipe.CallEngine.RoomSupervisor do
  @moduledoc false

  use DynamicSupervisor

  alias Vxpipe.CallEngine.Command.{
    AttachConnection,
    CreateRoom,
    JoinParticipant,
    KeypadInput,
    ParticipantTransferControl,
    SendText
  }

  alias Vxpipe.CallEngine.ResolvedCallPlan
  alias Vxpipe.CallEngine.ResolvedCallPlan.MediaPolicy
  alias Vxpipe.CallEngine.Archive.Handoff
  alias Vxpipe.CallEngine.Archive.Supervisor, as: ArchiveSupervisor
  alias Vxpipe.CallEngine.OpeningAudio.Settings, as: OpeningAudioSettings
  alias Vxpipe.CallEngine.MediaPolicy.{Authority, Snapshot}
  alias Vxpipe.CallEngine.Usage.Observation

  alias Vxpipe.CallEngine.{
    AgentProtocol,
    CallLifecycle,
    ConnectionSpeechPreparation,
    Error,
    Id,
    PlanStartup,
    RoomAuthority,
    ParticipantCapabilitySupervisor,
    ParticipantSupervisor,
    RoomIncarnationSupervisor,
    SpeechToTextRuntime
  }

  def start_link(_options) do
    DynamicSupervisor.start_link(__MODULE__, :ok, name: __MODULE__)
  end

  @impl true
  def init(:ok), do: DynamicSupervisor.init(strategy: :one_for_one)

  def create_room(%CreateRoom{} = command) do
    case Vxpipe.CallEngine.ProcessNames.entries({command.tenant_id, command.room_id}) do
      [] -> start_room(command)
      [_room] -> {:error, room_already_exists(command.room_id)}
    end
  end

  def start_call(%ResolvedCallPlan{} = plan, options) when is_list(options) do
    settings = Application.fetch_env!(:vxpipe_call_engine, Vxpipe.CallEngine.Application)

    options =
      Keyword.put_new(options, :credential_source, Keyword.get(settings, :credential_source))

    case Vxpipe.CallEngine.ProcessNames.entries({plan.tenant_id, plan.room_id}) do
      [] ->
        with {:ok, plan} <- pin_agent_protocol(plan),
             {:ok, opening_audio} <- opening_audio_settings(),
             runtime_options = Keyword.put(options, :opening_audio, opening_audio),
             :ok <- PlanStartup.validate(plan, plan_startup_options(runtime_options)) do
          archive = prepare_archive(options)
          start_planned_room(plan, runtime_options, archive)
        end

      [_room] ->
        {:error, room_already_exists(plan.room_id)}
    end
  end

  defp pin_agent_protocol(plan) do
    case AgentProtocol.pin(plan, ResolvedCallPlan.agent_protocol(plan)) do
      {:error, reason} when reason in [:invalid_protocol, :prompt_unavailable] ->
        {:error,
         Error.new(:unsupported_call_plan, "The agent protocol could not be resolved.",
           details: %{"path" => ["agent_protocol"]}
         )}

      result ->
        result
    end
  end

  def monitor_room(tenant_id, room_id, incarnation_id) do
    with {:ok, authority} <- lookup_room(tenant_id, room_id),
         %{incarnation_id: ^incarnation_id} <- GenServer.call(authority, :snapshot, 1_000) do
      {:ok, Process.monitor(authority)}
    else
      _unavailable -> {:error, :room_unavailable}
    end
  catch
    :exit, _reason -> {:error, :room_unavailable}
  end

  def admit_outgoing_call(tenant_id, room_id, incarnation_id, token) do
    admission_control(tenant_id, room_id, incarnation_id, token, :admit_outgoing)
  end

  def admit_call(tenant_id, room_id, incarnation_id, token),
    do: admission_control(tenant_id, room_id, incarnation_id, token, :admit_call)

  def cancel_call_admission(tenant_id, room_id, incarnation_id, token),
    do: admission_control(tenant_id, room_id, incarnation_id, token, :cancel_call_admission)

  def keypad_input(%KeypadInput{} = command) do
    with {:ok, authority} <- lookup_room(command.tenant_id, command.room_id) do
      GenServer.call(authority, {:keypad_input, command}, 1_000)
    else
      _missing -> {:error, :room_unavailable}
    end
  catch
    :exit, _reason -> {:error, :room_unavailable}
  end

  def end_call(tenant_id, room_id, incarnation_id) do
    with {:ok, authority} <- lookup_room(tenant_id, room_id) do
      GenServer.call(authority, {:end_call, incarnation_id}, 5_000)
    else
      _missing -> {:error, :room_unavailable}
    end
  catch
    :exit, _reason -> {:error, :room_unavailable}
  end

  def hangup_call(tenant_id, room_id, incarnation_id) do
    with {:ok, authority} <- lookup_room(tenant_id, room_id) do
      GenServer.call(authority, {:hangup_call, incarnation_id}, 5_000)
    else
      _missing -> {:error, :room_unavailable}
    end
  catch
    :exit, _reason -> {:error, :room_unavailable}
  end

  def cancel_outgoing_admission(tenant_id, room_id, incarnation_id, token) do
    admission_control(tenant_id, room_id, incarnation_id, token, :cancel_outgoing)
  end

  defp admission_control(tenant_id, room_id, incarnation_id, token, operation) do
    with {:ok, authority} <- lookup_room(tenant_id, room_id) do
      GenServer.call(authority, {operation, incarnation_id, token}, 5_000)
    else
      _missing -> {:error, :room_unavailable}
    end
  catch
    :exit, _reason -> {:error, :room_unavailable}
  end

  def join_participant(%JoinParticipant{} = command, expected_incarnation \\ nil) do
    case Vxpipe.CallEngine.ProcessNames.entries({command.tenant_id, command.room_id}) do
      [{room_authority, _value}] ->
        RoomAuthority.join_participant(room_authority, command, expected_incarnation)

      [] ->
        {:error, room_not_found(command.room_id)}
    end
  catch
    :exit, _reason ->
      {:error,
       Error.new(
         :room_start_failed,
         "The participant could not be admitted because the room became unavailable.",
         retryable: true
       )}
  end

  def participant_snapshot(tenant_id, room_id, participant_id) do
    with {:ok, participant, snapshot} <-
           ParticipantSupervisor.lookup(tenant_id, room_id, participant_id),
         true <-
           RoomAuthority.participant_committed?(tenant_id, room_id, participant_id, participant),
         true <- GenServer.whereis(participant) != nil do
      {:ok, snapshot}
    else
      _missing ->
        {:error,
         Error.new(
           :participant_not_found,
           "The participant does not exist.",
           details: %{"participant_id" => participant_id}
         )}
    end
  end

  @spec record_telephony_usage([Observation.t()]) ::
          :ok | {:error, :invalid_telephony_usage | :room_not_found}
  def record_telephony_usage(
        [
          %Observation{
            tenant_id: tenant_id,
            capability: :telephony,
            attribution: %{room_id: room_id}
          }
          | _rest
        ] = observations
      )
      when is_binary(tenant_id) and is_binary(room_id) do
    case lookup_room(tenant_id, room_id) do
      {:ok, room_authority} ->
        send(room_authority, {:vxpipe_telephony_usage_observations, observations})
        :ok

      {:error, %Error{code: :room_not_found}} ->
        {:error, :room_not_found}
    end
  end

  def record_telephony_usage(_observations), do: {:error, :invalid_telephony_usage}

  def attach_connection(%AttachConnection{} = command, output_sink, source_control? \\ false)
      when is_boolean(source_control?) do
    case lookup_room(command.tenant_id, command.room_id) do
      {:ok, room_authority} ->
        room_monitor = Process.monitor(room_authority)

        case RoomAuthority.attach_connection(
               room_authority,
               command,
               self(),
               output_sink,
               room_monitor,
               source_control?
             ) do
          {:ok, role, selected_runtime, admission, input_mode, output_mode, attempt_id} ->
            result =
              start_connection_speech_to_text(
                room_authority,
                command,
                role,
                selected_runtime
              )

            case result do
              {:ok, media_ingress} ->
                {:ok, room_authority, room_monitor, media_ingress, admission, input_mode,
                 output_mode, attempt_id}

              {:error, %Error{} = error} ->
                Process.demonitor(room_monitor, [:flush])
                {:error, error}
            end

          {:error, %Error{} = error} ->
            Process.demonitor(room_monitor, [:flush])
            {:error, error}
        end

      {:error, %Error{} = error} ->
        {:error, error}
    end
  end

  @spec activate_speech_to_text(AttachConnection.t()) ::
          {:ok, pid() | nil} | {:error, Error.t()}
  def activate_speech_to_text(%AttachConnection{} = command) do
    with {:ok, authority} <- lookup_room(command.tenant_id, command.room_id) do
      case RoomAuthority.speech_to_text_configuration(authority, command) do
        {:ready, ingress} ->
          {:ok, ingress}

        {:start, role, runtime} ->
          start_connection_speech_to_text(authority, command, role, runtime)

        {:error, %Error{}} = error ->
          error
      end
    end
  end

  @spec participant_transfer_control(ParticipantTransferControl.t()) ::
          :ok | {:error, Error.t()}
  def participant_transfer_control(%ParticipantTransferControl{} = command) do
    case lookup_room(command.tenant_id, command.room_id) do
      {:ok, room_authority} ->
        RoomAuthority.participant_transfer_control(room_authority, command)

      {:error, %Error{} = error} ->
        {:error, error}
    end
  end

  def prepare_transfer_media(%AttachConnection{} = command, attempt_id) do
    with {:ok, authority} <- lookup_room(command.tenant_id, command.room_id),
         do: RoomAuthority.prepare_transfer_media(authority, command, attempt_id)
  end

  defp start_connection_speech_to_text(
         room_authority,
         command,
         :human,
         {%SpeechToTextRuntime{} = runtime, participant_supervisor}
       ) do
    with {:ok, policy} <- initial_speech_policy(command.incarnation_id),
         {:ok, capability, ingress} <-
           ParticipantCapabilitySupervisor.start_speech_to_text(
             participant_supervisor,
             room_authority,
             command,
             runtime.provider,
             runtime.media_ingress
             |> Keyword.put(:input_admission, :closed)
             |> Keyword.put(:activity_agent_id, runtime.activity_agent_id),
             speech_to_text_usage(runtime),
             provider_private: runtime.provider_private,
             initial_policy: policy,
             activity_agent_id: runtime.activity_agent_id
           ) do
      bind_connection_speech_to_text(
        room_authority,
        command,
        capability,
        ingress
      )
    else
      _error -> attachment_speech_to_text_failed(room_authority, command)
    end
  end

  defp start_connection_speech_to_text(
         room_authority,
         command,
         :human,
         {:planned, runtime, participant, participant_supervisor}
       ) do
    timeout = min(DateTime.diff(command.deadline, DateTime.utc_now(), :millisecond), 5_000)

    case ConnectionSpeechPreparation.run(
           runtime.plan,
           participant,
           runtime.startup_options,
           timeout
         ) do
      {:ok, selected} ->
        start_connection_speech_to_text(
          room_authority,
          command,
          :human,
          {selected, participant_supervisor}
        )

      {:error, _reason} ->
        attachment_speech_to_text_failed(room_authority, command)
    end
  end

  defp start_connection_speech_to_text(
         _room_authority,
         _command,
         _role,
         _selected_runtime
       ) do
    {:ok, nil}
  end

  defp initial_speech_policy(incarnation_id) do
    with authority when is_pid(authority) <- Authority.whereis(incarnation_id),
         %Snapshot{} = snapshot <- Authority.snapshot(authority, 1_000),
         true <- Snapshot.valid?(snapshot) do
      {:ok, snapshot}
    else
      _unavailable -> {:error, :media_policy_unavailable}
    end
  catch
    :exit, _reason -> {:error, :media_policy_unavailable}
  end

  defp speech_to_text_usage(%SpeechToTextRuntime{} = runtime) do
    [
      call_id: runtime.call_id,
      participant_id: runtime.participant_id,
      activation_id: runtime.activation_id,
      provider: runtime.usage_provider
    ]
  end

  defp bind_connection_speech_to_text(
         room_authority,
         command,
         capability,
         ingress
       ) do
    case RoomAuthority.bind_speech_to_text(
           room_authority,
           command,
           self(),
           capability,
           ingress
         ) do
      :ok ->
        {:ok, ingress}

      {:error, _reason} ->
        :ok =
          ParticipantCapabilitySupervisor.stop_speech_to_text(capability)

        attachment_speech_to_text_failed(room_authority, command)
    end
  end

  defp attachment_speech_to_text_failed(room_authority, command) do
    case CallLifecycle.startup_failed(command.incarnation_id, :speech_to_text_unavailable) do
      :ok -> :ok
      {:ignored, status} when status in [:expired, :failed] -> :ok
      {:ignored, :ready} -> RoomAuthority.detach_connection(room_authority, command, self())
      {:error, :unavailable} -> RoomAuthority.detach_connection(room_authority, command, self())
    end

    {:error,
     Error.new(
       :speech_to_text_unavailable,
       "The speech-to-text capability could not be started.",
       retryable: true
     )}
  end

  def send_text(%SendText{} = command) do
    case lookup_room(command.tenant_id, command.room_id) do
      {:ok, room_authority} -> RoomAuthority.send_text(room_authority, command)
      {:error, %Error{} = error} -> {:error, error}
    end
  end

  defp start_room(command) do
    incarnation_id = Id.generate(:room_incarnation)
    options = [command: command, incarnation_id: incarnation_id]

    case DynamicSupervisor.start_child(__MODULE__, {RoomIncarnationSupervisor, options}) do
      {:ok, _supervisor} ->
        {:ok, RoomAuthority.snapshot(command.tenant_id, command.room_id)}

      {:error, {:shutdown, {:failed_to_start_child, RoomAuthority, {:already_started, _pid}}}} ->
        {:error, room_already_exists(command.room_id)}

      {:error, _reason} ->
        {:error,
         Error.new(
           :room_start_failed,
           "The room incarnation could not be started.",
           retryable: true
         )}
    end
  end

  defp start_planned_room(plan, runtime_options, archive) do
    incarnation_id = Id.generate(:room_incarnation)

    options = [
      plan: plan,
      data_request_source: Vxpipe.CallEngine.DataRequest.Destination.source(runtime_options),
      diagnostics:
        Application.fetch_env!(:vxpipe_call_engine, Vxpipe.CallEngine.Application)
        |> Keyword.get(:diagnostics, []),
      incarnation_id: incarnation_id,
      start_command_id: Id.generate(:command),
      speech_runtime: Keyword.get(runtime_options, :speech_runtime, []),
      agent_request_options: Keyword.get(runtime_options, :agent_request_options, []),
      credential_source: Keyword.get(runtime_options, :credential_source),
      archive_handoff: archive.handoff,
      archive_source_policy: archive.source_policy,
      call_lifecycle: call_lifecycle_options(runtime_options),
      live_inspection: live_inspection_options(),
      recording_configured:
        Keyword.get(Keyword.get(runtime_options, :recording, []), :enabled, false),
      recording: recording_options(plan, runtime_options),
      room_mixer: room_mixer_options(plan.wait_sound_assets),
      transcript_router: transcript_router_options(),
      opening_audio: Keyword.fetch!(runtime_options, :opening_audio),
      mcp_integrations: Keyword.get(runtime_options, :mcp_integrations),
      remote_mcp_connection_provider:
        Keyword.get(runtime_options, :remote_mcp_connection_provider),
      remote_mcp_protocol_client: Keyword.get(runtime_options, :remote_mcp_protocol_client),
      outbound_leg_connector: Keyword.get(runtime_options, :outbound_leg_connector),
      outgoing_admission: Keyword.get(runtime_options, :outgoing_admission),
      call_admission: Keyword.get(runtime_options, :call_admission),
      media_policy_ceiling:
        Keyword.get(runtime_options, :media_policy_ceiling, MediaPolicy.inherit())
    ]

    case DynamicSupervisor.start_child(__MODULE__, {RoomIncarnationSupervisor, options}) do
      {:ok, supervisor} ->
        source_started(archive.handoff, supervisor)
        {:ok, RoomAuthority.snapshot(plan.tenant_id, plan.room_id)}

      {:error, {:shutdown, {:failed_to_start_child, RoomAuthority, {:already_started, _pid}}}} ->
        source_stopped(archive.handoff, :room_already_exists)
        {:error, room_already_exists(plan.room_id)}

      {:error, _reason} ->
        source_stopped(archive.handoff, :room_start_failed)

        {:error,
         Error.new(
           :room_start_failed,
           "The room incarnation could not be started.",
           retryable: true
         )}
    end
  end

  defp prepare_archive(runtime_options) do
    source_policy = archive_source_policy(runtime_options)

    case Keyword.get(runtime_options, :archive_handoff) do
      %Handoff{} = handoff ->
        %{handoff: handoff, source_policy: source_policy}

      nil ->
        %{handoff: open_archive(runtime_options), source_policy: source_policy}
    end
  end

  defp open_archive(runtime_options) do
    archive = Keyword.get(runtime_options, :archive, enabled: false)

    if Keyword.get(archive, :enabled, false) do
      archive
      |> Keyword.drop([:enabled, :source_policy])
      |> ArchiveSupervisor.open()
      |> case do
        {:ok, handoff} -> handoff
        {:error, _reason} -> nil
      end
    end
  end

  defp archive_source_policy(runtime_options) do
    runtime_options
    |> Keyword.get(:archive, [])
    |> Keyword.get(:source_policy, %{"revision" => 0})
  end

  defp source_started(nil, _source), do: :ok
  defp source_started(handoff, source), do: Handoff.source_started(handoff, source)

  defp source_stopped(nil, _reason), do: :ok
  defp source_stopped(handoff, reason), do: Handoff.source_stopped(handoff, reason)

  defp recording_options(%{media_policy: %{record_audio: true}}, options),
    do: Keyword.get(options, :recording, enabled: false)

  defp recording_options(_plan, _options), do: [enabled: false]

  defp plan_startup_options(runtime_options) do
    speech_runtime = Keyword.get(runtime_options, :speech_runtime, [])
    settings = Application.fetch_env!(:vxpipe_call_engine, Vxpipe.CallEngine.Application)

    [
      owner: self(),
      agent_runtime: Keyword.fetch!(settings, :agent_runtime),
      agent_request_options: Keyword.get(runtime_options, :agent_request_options, []),
      credential_source: Keyword.get(runtime_options, :credential_source),
      mcp_integrations: Keyword.get(runtime_options, :mcp_integrations),
      opening_audio: Keyword.fetch!(runtime_options, :opening_audio),
      speech_to_text: Keyword.get(speech_runtime, :speech_to_text),
      speech_to_speech: Keyword.get(speech_runtime, :speech_to_speech),
      text_to_speech: Keyword.get(speech_runtime, :text_to_speech)
    ]
  end

  defp opening_audio_settings do
    settings = Application.fetch_env!(:vxpipe_call_engine, Vxpipe.CallEngine.Application)

    case settings |> Keyword.fetch!(:opening_audio) |> OpeningAudioSettings.new() do
      {:ok, opening_audio} ->
        {:ok, opening_audio}

      {:error, _reason} ->
        {:error,
         Error.new(
           :unsupported_call_plan,
           "The resolved call plan is not supported by this runtime.",
           details: %{
             "path" => ["opening_audio"],
             "reason" => "runtime configuration is invalid"
           }
         )}
    end
  end

  defp call_lifecycle_options(runtime_options) do
    defaults =
      :vxpipe_call_engine
      |> Application.fetch_env!(Vxpipe.CallEngine.Application)
      |> Keyword.fetch!(:call_lifecycle)

    Keyword.merge(defaults, Keyword.get(runtime_options, :call_lifecycle, []))
  end

  defp live_inspection_options do
    :vxpipe_call_engine
    |> Application.fetch_env!(Vxpipe.CallEngine.Application)
    |> Keyword.fetch!(:live_inspection)
  end

  # Plans prepared before room formats were pinned contain 48 kHz mono assets.
  defp room_mixer_options(prepared) do
    format =
      Map.get(prepared, :room_format) || %{sample_rate: 48_000, channels: 1, frame_samples: 960}

    :vxpipe_call_engine
    |> Application.fetch_env!(Vxpipe.CallEngine.Application)
    |> Keyword.fetch!(:room_mixer)
    |> Keyword.merge(Map.to_list(format))
  end

  defp transcript_router_options do
    :vxpipe_call_engine
    |> Application.fetch_env!(Vxpipe.CallEngine.Application)
    |> Keyword.fetch!(:transcript_router)
  end

  defp lookup_room(tenant_id, room_id) do
    case Vxpipe.CallEngine.ProcessNames.entries({tenant_id, room_id}) do
      [{room_authority, _value}] -> {:ok, room_authority}
      [] -> {:error, room_not_found(room_id)}
    end
  end

  defp room_already_exists(room_id) do
    Error.new(
      :room_already_exists,
      "The room already exists.",
      details: %{"room_id" => room_id}
    )
  end

  defp room_not_found(room_id) do
    Error.new(
      :room_not_found,
      "The room does not exist.",
      details: %{"room_id" => room_id}
    )
  end
end
