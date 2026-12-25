defmodule Vxpipe.CallEngine do
  @moduledoc """
  Owns Vxpipe's protocol-neutral call lifecycle and processing runtime.
  """

  alias Vxpipe.CallEngine.Command.{
    AttachConnection,
    CreateRoom,
    JoinParticipant,
    KeypadInput,
    ParticipantTransferControl,
    SendText
  }

  alias Vxpipe.CallEngine.{FlowDefinition, CallInvocation, FlowDefinitionCompiler}
  alias Vxpipe.CallEngine.ConnectionAttachment
  alias Vxpipe.CallEngine.FlowValidation
  alias Vxpipe.CallEngine.Error
  alias Vxpipe.CallEngine.Media.{AudioFrame, Ingress, NormalizedFrame}
  alias Vxpipe.CallEngine.LiveInspection.Buffer, as: LiveInspectionBuffer
  alias Vxpipe.CallEngine.RemoteMCP.{CatalogStore, IntegrationCatalog}
  alias Vxpipe.CallEngine.ResolvedCallPlan
  alias Vxpipe.CallEngine.RoomSupervisor
  alias Vxpipe.CallEngine.RoomAudioHandle
  alias Vxpipe.CallEngine.RoomMixer.Subscription

  @spec compile_flow(FlowDefinition.t(), CallInvocation.t(), map(), keyword()) ::
          {:ok, ResolvedCallPlan.t()} | {:error, Error.t()}
  def compile_flow(flow_definition, invocation, registries, options \\ [])

  def compile_flow(
        %FlowDefinition{} = flow_definition,
        %CallInvocation{} = invocation,
        registries,
        options
      )
      when is_map(registries) and is_list(options) do
    {catalog_store, compiler_options} =
      Keyword.pop(options, :mcp_catalog_store, CatalogStore)

    with {:ok, integrations} <- catalog_snapshot(catalog_store) do
      registries = Map.put(registries, :mcp_integrations, integrations)
      FlowDefinitionCompiler.compile(flow_definition, invocation, registries, compiler_options)
    end
  end

  @doc """
  Starts a resolved room. With `call_admission: {owner_pid, token_ref}`, entry
  preparation waits for that owner to call `admit_call/4` after durable binding.
  Owner death closes a still-pending room. This gate does not itself authorize or
  persist admission, and does not submit incoming carrier answers.
  """
  @spec start_call(ResolvedCallPlan.t(), keyword()) ::
          {:ok, Vxpipe.CallEngine.Room.Snapshot.t()} | {:error, Error.t()}
  def start_call(%ResolvedCallPlan{} = plan, options \\ []) when is_list(options) do
    with {:ok, plan} <- prepare_call_audio(plan, options),
         {:ok, runtime_options} <- runtime_options(plan, options) do
      RoomSupervisor.start_call(plan, runtime_options)
    end
  end

  @doc "Releases a gated resolved call using its controller's exact incarnation and token."
  def admit_call(tenant_id, room_id, incarnation_id, token)
      when is_binary(tenant_id) and is_binary(room_id) and is_binary(incarnation_id) and
             is_reference(token),
      do: RoomSupervisor.admit_call(tenant_id, room_id, incarnation_id, token)

  @doc "Cancels a gated resolved call using its controller's exact incarnation and token."
  def cancel_call_admission(tenant_id, room_id, incarnation_id, token)
      when is_binary(tenant_id) and is_binary(room_id) and is_binary(incarnation_id) and
             is_reference(token),
      do: RoomSupervisor.cancel_call_admission(tenant_id, room_id, incarnation_id, token)

  @doc "Release one outgoing admission after its durable room-start projection commits."
  def admit_outgoing_call(tenant_id, room_id, incarnation_id, token)
      when is_binary(tenant_id) and is_binary(room_id) and is_binary(incarnation_id) and
             is_reference(token),
      do: RoomSupervisor.admit_outgoing_call(tenant_id, room_id, incarnation_id, token)

  @doc "Cancel an outgoing admission using its controller's exact incarnation and token."
  def cancel_outgoing_admission(tenant_id, room_id, incarnation_id, token)
      when is_binary(tenant_id) and is_binary(room_id) and is_binary(incarnation_id) and
             is_reference(token),
      do: RoomSupervisor.cancel_outgoing_admission(tenant_id, room_id, incarnation_id, token)

  @doc "Prepares and pins wait/cue audio before admission without starting a room."
  @spec prepare_call_audio(ResolvedCallPlan.t(), keyword()) ::
          {:ok, ResolvedCallPlan.t()} | {:error, Error.t()}
  def prepare_call_audio(plan, options \\ [])

  def prepare_call_audio(
        %ResolvedCallPlan{wait_sound_assets: %Vxpipe.CallEngine.WaitSounds.PreparedAssets{}} =
          plan,
        _options
      ),
      do: {:ok, plan}

  def prepare_call_audio(%ResolvedCallPlan{} = plan, options) do
    plan = struct!(ResolvedCallPlan, Map.from_struct(plan))
    Vxpipe.CallEngine.WaitSounds.Preparation.prepare(plan, options)
  end

  @spec create_room(CreateRoom.t()) ::
          {:ok, Vxpipe.CallEngine.Room.Snapshot.t()} | {:error, Error.t()}
  def create_room(%CreateRoom{} = command) do
    if DateTime.compare(command.deadline, DateTime.utc_now()) == :gt do
      RoomSupervisor.create_room(command)
    else
      {:error,
       Error.new(
         :deadline_exceeded,
         "The create-room command deadline has elapsed."
       )}
    end
  end

  @spec participant_snapshot(String.t(), String.t(), String.t()) ::
          {:ok, Vxpipe.CallEngine.Participant.Snapshot.t()} | {:error, Error.t()}
  def participant_snapshot(tenant_id, room_id, participant_id)
      when is_binary(tenant_id) and is_binary(room_id) and is_binary(participant_id) do
    RoomSupervisor.participant_snapshot(tenant_id, room_id, participant_id)
  end

  @doc "Monitors one exact room incarnation without attaching a participant or media connection."
  @spec monitor_room(String.t(), String.t(), String.t()) ::
          {:ok, reference()} | {:error, :room_unavailable}
  def monitor_room(tenant_id, room_id, incarnation_id)
      when is_binary(tenant_id) and is_binary(room_id) and is_binary(incarnation_id),
      do: RoomSupervisor.monitor_room(tenant_id, room_id, incarnation_id)

  @doc """
  Monitors completion of the exact room's supervision tree, including cleanup
  after its authority exits. A missing incarnation is unavailable, not evidence
  of successful termination. Gateway-owned resources require separate completion.
  Callers must distinguish orderly shutdown from a killed/crashed supervisor;
  abnormal termination alone does not prove child cleanup completed.
  """
  @spec monitor_room_completion(String.t(), String.t(), String.t()) ::
          {:ok, reference()} | {:error, :room_unavailable}
  def monitor_room_completion(tenant_id, room_id, incarnation_id)
      when is_binary(tenant_id) and is_binary(room_id) and is_binary(incarnation_id),
      do: Vxpipe.CallEngine.RoomIncarnationSupervisor.monitor(tenant_id, room_id, incarnation_id)

  @doc "Submits a keypad press from a trusted phone leg to its room incarnation."
  @spec keypad_input(String.t(), String.t(), String.t(), String.t(), String.t(), map()) ::
          {:ok, :applied | :started | {:ignored | :failed, atom()}}
          | {:error, :invalid_keypad_input | :room_unavailable}
  def keypad_input(tenant, room, incarnation, participant, key, event) do
    with {:ok, command} <- KeypadInput.new(tenant, room, incarnation, participant, key, event) do
      RoomSupervisor.keypad_input(command)
    end
  end

  @doc "Ends one exact room incarnation after a trusted host observes remote hangup."
  @spec end_call(String.t(), String.t(), String.t()) :: :ok | {:error, :room_unavailable}
  def end_call(tenant_id, room_id, incarnation_id)
      when is_binary(tenant_id) and is_binary(room_id) and is_binary(incarnation_id),
      do: RoomSupervisor.end_call(tenant_id, room_id, incarnation_id)

  @doc "Withdraws outstanding decisions for a disabled destination in local rooms."
  defdelegate revoke_data_destination(tenant, id),
    to: Vxpipe.CallEngine.DataRequest.Revocation,
    as: :revoke

  @doc "Resolves a request only for its authenticated destination while the writer exists."
  defdelegate data_request_target(destination, id),
    to: Vxpipe.CallEngine.DataRequest.Index,
    as: :lookup

  @doc "Checks the patch size and returns the room writer's canonical digest for replay."
  defdelegate external_variable_digest(values),
    to: Vxpipe.CallEngine.CallVariables.ExternalPatch,
    as: :digest

  @doc "Commits an authenticated external update on one running incarnation only."
  defdelegate patch_variables(principal, id, values),
    to: Vxpipe.CallEngine.RoomAuthority.VariableUpdates,
    as: :submit

  @doc "Requests API hangup for one trusted exact incarnation; completion requires separate resource evidence."
  @spec hangup_call(String.t(), String.t(), String.t()) :: :ok | {:error, :room_unavailable}
  def hangup_call(tenant_id, room_id, incarnation_id)
      when is_binary(tenant_id) and is_binary(room_id) and is_binary(incarnation_id),
      do: RoomSupervisor.hangup_call(tenant_id, room_id, incarnation_id)

  @spec inspect_live_call(String.t(), String.t()) ::
          {:ok, Vxpipe.CallEngine.LiveInspection.Snapshot.t()} | {:error, :call_not_live}
  def inspect_live_call(tenant_id, call_id) when is_binary(tenant_id) and is_binary(call_id) do
    LiveInspectionBuffer.snapshot(tenant_id, call_id)
  end

  @doc "Records trusted, provider-neutral carrier usage without blocking the live room."
  @spec record_telephony_usage([Vxpipe.CallEngine.Usage.Observation.t()]) ::
          :ok | {:error, :invalid_telephony_usage | :room_not_found}
  def record_telephony_usage(observations) when is_list(observations) do
    RoomSupervisor.record_telephony_usage(observations)
  end

  @spec join_participant(JoinParticipant.t()) ::
          {:ok, Vxpipe.CallEngine.Participant.Snapshot.t()} | {:error, Error.t()}
  @spec join_participant(JoinParticipant.t(), String.t() | nil) ::
          {:ok, Vxpipe.CallEngine.Participant.Snapshot.t()} | {:error, Error.t()}
  def join_participant(%JoinParticipant{} = command, expected_incarnation \\ nil)
      when is_nil(expected_incarnation) or is_binary(expected_incarnation) do
    if DateTime.compare(command.deadline, DateTime.utc_now()) == :gt do
      RoomSupervisor.join_participant(command, expected_incarnation)
    else
      {:error,
       Error.new(
         :deadline_exceeded,
         "The join-participant command deadline has elapsed."
       )}
    end
  end

  @spec attach_connection(AttachConnection.t()) ::
          {:ok, ConnectionAttachment.t()} | {:error, Error.t()}
  def attach_connection(
        %AttachConnection{} = command,
        output_sink \\ nil,
        source_control? \\ false
      )
      when is_boolean(source_control?) do
    if DateTime.compare(command.deadline, DateTime.utc_now()) == :gt do
      case RoomSupervisor.attach_connection(command, output_sink, source_control?) do
        {:ok, room_authority, room_monitor, media_ingress, admission, room_audio_input_mode,
         room_audio_output_mode, transfer_attempt_id} ->
          case RoomAudioHandle.resolve(command.incarnation_id) do
            {:ok, room_audio} ->
              {:ok,
               %ConnectionAttachment{
                 admission: admission,
                 connection: self(),
                 room_authority: room_authority,
                 source_control?: source_control?,
                 speech_to_speech_input: Vxpipe.CallEngine.STSInputHandle.new(command, self()),
                 room_monitor: room_monitor,
                 media_ingress: media_ingress,
                 room_audio: room_audio,
                 room_audio_input_mode: room_audio_input_mode(room_audio, room_audio_input_mode),
                 room_audio_output_mode:
                   room_audio_output_mode(room_audio, room_audio_output_mode),
                 transfer_attempt_id: transfer_attempt_id
               }}

            {:error, :unavailable} ->
              {:error,
               Error.new(
                 :room_audio_unavailable,
                 "The room audio pipeline is unavailable.",
                 retryable: true
               )}
          end

        {:error, %Error{} = error} ->
          {:error, error}
      end
    else
      {:error,
       Error.new(
         :deadline_exceeded,
         "The attach-connection command deadline has elapsed."
       )}
    end
  end

  @doc """
  Starts configured STT for a main-room connection, preserving any existing instance.

  Call from the process that owns the attached connection. Returns `nil` when that
  participant has no configured STT.
  """
  @spec activate_speech_to_text(AttachConnection.t()) :: {:ok, pid() | nil} | {:error, Error.t()}
  def activate_speech_to_text(%AttachConnection{} = command) do
    if DateTime.compare(command.deadline, DateTime.utc_now()) == :gt do
      RoomSupervisor.activate_speech_to_text(command)
    else
      {:error,
       Error.new(:deadline_exceeded, "The speech-to-text activation deadline has elapsed.")}
    end
  end

  @spec participant_transfer_control(ParticipantTransferControl.t()) ::
          :ok | {:error, Error.t()}
  def participant_transfer_control(%ParticipantTransferControl{} = command) do
    if DateTime.compare(command.deadline, DateTime.utc_now()) == :gt do
      RoomSupervisor.participant_transfer_control(command)
    else
      {:error,
       Error.new(
         :deadline_exceeded,
         "The participant-transfer-control command deadline has elapsed."
       )}
    end
  end

  @doc "Allocates private transfer media configuration without granting room admission."
  @spec prepare_transfer_media(AttachConnection.t(), String.t()) ::
          {:ok, map()} | {:error, Error.t()}
  def prepare_transfer_media(%AttachConnection{} = command, attempt_id),
    do: RoomSupervisor.prepare_transfer_media(command, attempt_id)

  @spec push_audio(ConnectionAttachment.t(), AudioFrame.t()) ::
          :ok
          | {:error,
             :media_overloaded
             | :queue_full
             | :speech_to_text_unavailable
             | :stale_frame
             | :unavailable
             | :wrong_connection
             | :wrong_track}
  def push_audio(%ConnectionAttachment{media_ingress: nil}, %AudioFrame{}) do
    {:error, :speech_to_text_unavailable}
  end

  def push_audio(%ConnectionAttachment{media_ingress: media_ingress}, %AudioFrame{} = frame) do
    Ingress.push(media_ingress, frame)
  end

  @doc "Resolves the caller's independently prepared STS microphone input."
  def speech_to_speech_input_configuration(%ConnectionAttachment{speech_to_speech_input: nil}),
    do: {:error, :speech_to_speech_unavailable}

  def speech_to_speech_input_configuration(%ConnectionAttachment{speech_to_speech_input: handle}),
    do: Vxpipe.CallEngine.STSInputHandle.configuration(handle)

  @doc "Offers a source PCM frame to STS independently of human STT admission."
  def push_speech_to_speech_audio(
        %ConnectionAttachment{speech_to_speech_input: nil},
        %AudioFrame{}
      ),
      do: {:error, :speech_to_speech_unavailable}

  def push_speech_to_speech_audio(
        %ConnectionAttachment{speech_to_speech_input: handle},
        %AudioFrame{} = frame
      ),
      do: Vxpipe.CallEngine.STSInputHandle.push(handle, frame)

  @spec room_audio_configuration(ConnectionAttachment.t()) :: {:ok, map()} | :disabled
  def room_audio_configuration(%ConnectionAttachment{room_audio_input_mode: :disabled}),
    do: :disabled

  def room_audio_configuration(%ConnectionAttachment{
        room_audio_input_mode: :enabled,
        room_audio: %RoomAudioHandle{} = handle
      }) do
    {:ok, handle.configuration}
  end

  @spec register_room_audio_enforcer(ConnectionAttachment.t(), pid()) ::
          {:ok, Vxpipe.CallEngine.MediaPolicy.Snapshot.t()} | {:error, :disabled | term()}
  def register_room_audio_enforcer(%ConnectionAttachment{room_audio: nil}, enforcer)
      when is_pid(enforcer),
      do: {:error, :disabled}

  def register_room_audio_enforcer(
        %ConnectionAttachment{room_audio: %RoomAudioHandle{} = handle, connection: connection},
        enforcer
      )
      when is_pid(enforcer) do
    RoomAudioHandle.register_enforcer(handle, enforcer, connection)
  end

  @spec push_room_audio(ConnectionAttachment.t(), NormalizedFrame.t()) ::
          :ok | {:error, :disabled | term()}
  def push_room_audio(
        %ConnectionAttachment{room_audio_input_mode: :disabled},
        %NormalizedFrame{}
      ),
      do: {:error, :disabled}

  def push_room_audio(
        %ConnectionAttachment{
          room_audio_input_mode: :enabled,
          room_audio: %RoomAudioHandle{} = handle
        },
        %NormalizedFrame{} = frame
      ) do
    RoomAudioHandle.push(handle, frame)
  end

  @spec room_audio_output_configuration(ConnectionAttachment.t()) ::
          {:ok, %{mode: :full_mix | :mix_minus}} | :disabled
  def room_audio_output_configuration(%ConnectionAttachment{room_audio_output_mode: :disabled}),
    do: :disabled

  def room_audio_output_configuration(%ConnectionAttachment{room_audio_output_mode: :mix_minus}),
    do: {:ok, %{mode: :mix_minus}}

  def room_audio_output_configuration(%ConnectionAttachment{room_audio_output_mode: :full_mix}),
    do: {:ok, %{mode: :full_mix}}

  @spec subscribe_room_audio(ConnectionAttachment.t(), keyword()) ::
          {:ok, Vxpipe.CallEngine.RoomMixer.Subscription.t()} | {:error, term()}
  def subscribe_room_audio(
        %ConnectionAttachment{
          room_audio_output_mode: mode,
          room_audio: %RoomAudioHandle{} = handle
        },
        options
      )
      when mode in [:full_mix, :mix_minus] and is_list(options) do
    RoomAudioHandle.subscribe(handle, Keyword.put(options, :mode, mode))
  end

  def subscribe_room_audio(%ConnectionAttachment{}, options) when is_list(options),
    do: {:error, :disabled}

  @doc false
  def room_audio_subscription_readiness(%Subscription{} = subscription),
    do: Subscription.readiness(subscription)

  @doc false
  def hold_room_audio(%Subscription{} = subscription, generation),
    do: Subscription.hold(subscription, generation)

  @doc false
  def release_room_audio(%Subscription{} = subscription, generation),
    do: Subscription.release(subscription, generation)

  @spec take_room_audio(Subscription.t(), pos_integer()) ::
          {:ok, [Vxpipe.CallEngine.Media.MixedFrame.t()]} | {:error, term()}
  def take_room_audio(%Subscription{} = subscription, maximum_frames)
      when is_integer(maximum_frames) and maximum_frames > 0 do
    Subscription.take(subscription, maximum_frames)
  end

  @spec send_text(SendText.t()) :: :ok | {:error, Error.t()}
  def send_text(%SendText{} = command) do
    if DateTime.compare(command.deadline, DateTime.utc_now()) == :gt do
      RoomSupervisor.send_text(command)
    else
      {:error,
       Error.new(
         :deadline_exceeded,
         "The send-text command deadline has elapsed."
       )}
    end
  end

  defp room_audio_input_mode(%RoomAudioHandle{}, :enabled), do: :enabled
  defp room_audio_input_mode(_room_audio, _mode), do: :disabled

  defp room_audio_output_mode(%RoomAudioHandle{}, :full_mix), do: :full_mix
  defp room_audio_output_mode(%RoomAudioHandle{}, :mix_minus), do: :mix_minus
  defp room_audio_output_mode(_room_audio, _mode), do: :disabled

  defp catalog_snapshot(catalog_store) do
    case CatalogStore.snapshot(catalog_store) do
      {:ok, %IntegrationCatalog{}} = result -> result
      _unavailable -> unavailable_catalog()
    end
  catch
    :exit, _reason -> unavailable_catalog()
  end

  defp runtime_options(plan, options) do
    if remote_tools?(plan) do
      {catalog_store, options} = Keyword.pop(options, :mcp_catalog_store, CatalogStore)

      with {:ok, source} <- IntegrationCatalog.restart_source(catalog_store) do
        {:ok, Keyword.put(options, :mcp_integrations, source)}
      else
        _invalid -> unavailable_catalog()
      end
    else
      {:ok, Keyword.delete(options, :mcp_integrations)}
    end
  end

  defp remote_tools?(plan) do
    Enum.any?(plan.participants, fn {_key, participant} ->
      Enum.any?(participant.tools, fn
        {_name, %ResolvedCallPlan.ToolBinding{type: :mcp}} -> true
        _binding -> false
      end)
    end)
  end

  defp unavailable_catalog do
    FlowValidation.invalid(
      :flow_resolution_failed,
      "The flow could not be resolved.",
      ["registries", "mcp_integrations"],
      "is unavailable"
    )
  end
end
