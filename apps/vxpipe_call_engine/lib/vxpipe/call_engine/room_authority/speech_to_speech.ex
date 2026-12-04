defmodule Vxpipe.CallEngine.RoomAuthority.SpeechToSpeech do
  @moduledoc """
  Room-side owner of one agent-owned speech-to-speech allocation.

  The provider-facing `Capability.SpeechToSpeech` never publishes to the room.
  It forwards policy-checked evidence as `vxpipe_sts_*` owner messages; this
  module is the only room path that turns that evidence into public
  `EventPublisher`/`TranscriptRouter` publications. Every publication reuses the
  existing transcript archive projection so STS history, usage and inspection
  stay on the established contracts.
  """

  alias Vxpipe.CallEngine.Capability.SpeechToSpeech, as: Capability
  alias Vxpipe.CallEngine.Capability.SpeechToSpeech.Tree
  alias Vxpipe.CallEngine.STSInputHandle

  alias Vxpipe.CallEngine.Event.{
    AgentSpeechStarted,
    AgentTurnCompleted,
    AgentTurnInterrupted
  }

  alias Vxpipe.CallEngine.RoomAuthority.SpeechToSpeech.{
    ActivityControl,
    AgentTranscript,
    CallerTurns,
    Evidence,
    OriginRecovery,
    ToolStartup,
    ToolEvents,
    Tools
  }

  import Evidence,
    only: [
      agent_connection: 1,
      turn_key: 1,
      agent_participant: 1,
      agent_fields: 3
    ]

  alias Vxpipe.CallEngine.{Error, Id, RoomCapabilitySupervisor, SpeechToSpeechRuntime}
  alias Vxpipe.CallEngine.MediaPolicy.{Authority, Snapshot}

  alias Vxpipe.CallEngine.RoomAuthority.{
    ConnectionLifecycle,
    EventPublisher,
    State,
    STTAudioAdmission
  }

  alias Vxpipe.CallEngine.RoomAuthority.STSSourceCutover
  alias Vxpipe.CallEngine.Usage.ProviderContext

  @spec bind_capability(State.t(), pid(), String.t(), String.t() | nil) :: State.t()
  def bind_capability(%State{} = state, capability, agent_id, activation_id \\ nil)
      when is_pid(capability) and is_binary(agent_id) do
    ToolStartup.cancel_timer(state)

    if state.speech_to_speech_monitor,
      do: Process.demonitor(state.speech_to_speech_monitor, [:flush])

    %{
      state
      | speech_to_speech_capability: %{
          pid: capability,
          participant_id: agent_id,
          activation_id: activation_id,
          provider_ready?: false,
          tools_ready?: true,
          mcp_owner: nil,
          mcp_deadline: nil,
          mcp_timer: nil,
          input_epoch: nil,
          activity_turn: nil,
          monitor: nil
        },
        speech_to_speech_monitor: Process.monitor(capability),
        speech_to_speech_ready?: false,
        sts_turns: %{},
        sts_output_sequence: 0,
        sts_caller_turns: %{},
        sts_caller_sequence: 0,
        sts_tool_calls: %{},
        sts_tool_sequence: 0
    }
  end

  @spec ready?(State.t()) :: boolean()
  def ready?(%State{speech_to_speech_capability: nil}), do: false
  def ready?(%State{speech_to_speech_ready?: ready?}), do: ready?

  defdelegate current?(state, candidate), to: Evidence

  @spec handle_ready(State.t(), pid()) :: {:ok, State.t()} | {:error, atom()}
  defdelegate handle_ready(state, capability), to: ToolStartup, as: :provider_ready

  defdelegate handle_activity_origin_changed(state, capability, revision), to: OriginRecovery
  defdelegate recover(state), to: OriginRecovery

  @type turn_ref :: String.t() | reference()

  def handle_input_event(%State{} = state, capability, evidence) do
    if current?(state, capability) and is_pid(state.media_policy_authority) do
      policy = Authority.snapshot(state.media_policy_authority)

      case CallerTurns.handle(state, capability, evidence, policy) do
        {:ok, state} -> state
        {:error, :pending_caller_overflow} -> stop(state)
      end
    else
      state
    end
  catch
    :exit, _reason -> state
  end

  @spec handle_turn_started(State.t(), pid(), String.t(), turn_ref(), pos_integer()) :: State.t()
  def handle_turn_started(%State{} = state, capability, agent_id, provider_turn)
      when is_binary(agent_id) and (is_binary(provider_turn) or is_reference(provider_turn)),
      do: handle_turn_started(state, capability, agent_id, provider_turn, 1)

  def handle_turn_started(%State{} = state, capability, agent_id, provider_turn, sequence)
      when is_binary(agent_id) and (is_binary(provider_turn) or is_reference(provider_turn)) do
    if is_integer(sequence) and sequence > state.sts_output_sequence and
         Evidence.current_agent?(state, capability, agent_id) and
         not Map.has_key?(state.sts_turns, turn_key(provider_turn)) do
      case agent_connection(state) do
        {connection_id, connection} ->
          turn_key = turn_key(provider_turn)

          turn = %{
            agent_id: agent_id,
            provider_turn: turn_key,
            source_sequence: sequence,
            connection_id: connection_id,
            connection: connection.pid,
            command_id: Id.generate(:command),
            correlation_id: Id.generate(:turn),
            text_published?: false,
            overlapped?: false
          }

          state = %{state | sts_turns: Map.put(state.sts_turns, turn_key, turn)}
          state = Vxpipe.CallEngine.RoomAuthority.FirstMessage.sts_started(state, turn_key)

          event = struct!(AgentSpeechStarted, agent_fields(state, connection, turn))

          state = EventPublisher.publish(state, connection.pid, event)
          %{state | next_sequence: state.next_sequence + 1}

        nil ->
          state
      end
    else
      state
    end
  end

  @spec handle_agent_transcript(
          State.t(),
          pid(),
          String.t(),
          String.t(),
          turn_ref(),
          non_neg_integer()
        ) :: State.t()
  def handle_agent_transcript(
        %State{} = state,
        capability,
        agent_id,
        text,
        provider_turn,
        played_ms,
        interval \\ 0
      )
      when is_binary(agent_id) and is_binary(text) and
             (is_binary(provider_turn) or is_reference(provider_turn)) and
             is_integer(played_ms),
      do:
        AgentTranscript.publish(
          state,
          capability,
          agent_id,
          text,
          provider_turn,
          played_ms,
          interval,
          1
        )

  def handle_agent_transcript(
        %State{} = state,
        capability,
        agent_id,
        text,
        provider_turn,
        played_ms,
        interval,
        sequence
      )
      when is_binary(agent_id) and is_binary(text) and
             (is_binary(provider_turn) or is_reference(provider_turn)) and
             is_integer(played_ms) do
    AgentTranscript.publish(
      state,
      capability,
      agent_id,
      text,
      provider_turn,
      played_ms,
      interval,
      sequence
    )
  end

  @spec handle_turn_completed(State.t(), pid(), String.t(), turn_ref(), pos_integer()) ::
          State.t()
  def handle_turn_completed(state, capability, agent_id, provider_turn),
    do: handle_turn_completed(state, capability, agent_id, provider_turn, 1)

  def handle_turn_completed(%State{} = state, capability, agent_id, provider_turn, sequence)
      when is_binary(agent_id) and (is_binary(provider_turn) or is_reference(provider_turn)) do
    if Evidence.current_agent?(state, capability, agent_id) do
      case Map.fetch(state.sts_turns, turn_key(provider_turn)) do
        {:ok, %{source_sequence: ^sequence} = turn} ->
          outcome = if turn.overlapped?, do: :overlapped, else: :completed
          state = publish_terminal(state, turn, AgentTurnCompleted, %{outcome: outcome})

          state =
            Vxpipe.CallEngine.RoomAuthority.FirstMessage.sts_completed(
              state,
              turn_key(provider_turn)
            )

          retire_output(state, provider_turn, sequence)

        _unknown_or_stale ->
          state
      end
    else
      state
    end
  end

  @spec handle_interrupted(
          State.t(),
          pid(),
          String.t(),
          turn_ref(),
          non_neg_integer(),
          term(),
          pos_integer()
        ) ::
          State.t()
  def handle_interrupted(state, capability, agent_id, provider_turn, played_ms, prefix),
    do: handle_interrupted(state, capability, agent_id, provider_turn, played_ms, prefix, 1)

  def handle_interrupted(
        %State{} = state,
        capability,
        agent_id,
        provider_turn,
        played_ms,
        prefix,
        sequence
      )
      when is_binary(agent_id) and (is_binary(provider_turn) or is_reference(provider_turn)) and
             is_integer(played_ms) do
    if Evidence.current_agent?(state, capability, agent_id) do
      case Map.fetch(state.sts_turns, turn_key(provider_turn)) do
        {:ok, %{source_sequence: ^sequence} = turn} ->
          state =
            AgentTranscript.publish_prefix(
              state,
              capability,
              agent_id,
              provider_turn,
              played_ms,
              prefix,
              sequence
            )

          state =
            publish_terminal(state, turn, AgentTurnInterrupted, %{
              interrupted_by_participant_id: turn.agent_id,
              interrupted_by_connection_id: turn.connection_id,
              interruption_command_id: turn.command_id,
              interruption_correlation_id: turn.correlation_id,
              played_ms: played_ms
            })

          retire_output(state, provider_turn, sequence)

        _unknown_or_stale ->
          state
      end
    else
      state
    end
  end

  defp retire_output(state, provider_turn, sequence) do
    %{
      state
      | sts_turns: Map.delete(state.sts_turns, turn_key(provider_turn)),
        sts_output_sequence: max(state.sts_output_sequence, sequence)
    }
  end

  defp publish_terminal(state, turn, module, attributes) do
    case agent_connection(state) do
      {connection_id, connection}
      when connection_id == turn.connection_id and connection.pid == turn.connection ->
        event = struct!(module, Map.merge(agent_fields(state, connection, turn), attributes))
        state = EventPublisher.publish(state, connection.pid, event)
        %{state | next_sequence: state.next_sequence + 1}

      _missing ->
        state
    end
  end

  defdelegate handle_tool_call(
                state,
                capability,
                agent_id,
                call_ref,
                provider_turn,
                name,
                arguments
              ),
              to: Tools

  defdelegate handle_tool_cancelled(state, capability, agent_id, call_ref), to: Tools

  defdelegate handle_tool_event(state, capability, agent_id, evidence),
    to: ToolEvents,
    as: :handle

  @spec handle_unavailable(State.t(), pid(), term()) :: State.t()
  def handle_unavailable(%State{} = state, capability, _reason) do
    if current?(state, capability) do
      # Drop the monitor so its DOWN cannot notify attached connections a second time.
      if state.speech_to_speech_monitor,
        do: Process.demonitor(state.speech_to_speech_monitor, [:flush])

      ConnectionLifecycle.notify(state.connections, :agent_unavailable)

      %{
        state
        | speech_to_speech_capability: nil,
          speech_to_speech_monitor: nil,
          speech_to_speech_ready?: false,
          sts_turns: %{},
          sts_output_sequence: 0,
          sts_caller_turns: %{},
          sts_caller_sequence: 0,
          sts_tool_calls: %{},
          sts_tool_sequence: 0
      }
    else
      state
    end
  end

  @doc """
  Handles provider-driven speech onset (barge-in) through the room boundary.

  The capability has already fenced local playback and will follow with a
  `vxpipe_sts_interrupted` owner message that performs the public
  publication. This notification cannot interrupt again: by the time the room
  handles it, the capability may have admitted the reply to that new input.
  Only the generation-qualified interruption evidence publishes an outcome.
  """
  @spec handle_speech_started(State.t(), pid(), String.t(), turn_ref()) :: State.t()
  def handle_speech_started(%State{} = state, capability, _agent_id, _provider_turn)
      when is_pid(capability) do
    # A caller onset during an agent output is an overlap. With provider-owned
    # barge-in the output keeps playing and is labelled `:overlapped` when it
    # ends; with room-owned barge-in the capability fences it first and the
    # interruption event settles the turn instead.
    if current?(state, capability) do
      turns =
        Map.new(state.sts_turns, fn {key, turn} -> {key, %{turn | overlapped?: true}} end)

      %{state | sts_turns: turns}
    else
      state
    end
  end

  @spec offer_audio(State.t(), String.t(), binary()) :: :ok | {:error, term()}
  def offer_audio(%State{} = state, connection_id, pcm)
      when is_binary(connection_id) and is_binary(pcm) do
    with %{pid: capability} <- state.speech_to_speech_capability,
         connection when not is_nil(connection) <- Map.get(state.connections, connection_id),
         false <- MapSet.member?(state.held_participant_ids, connection.participant_id) do
      Capability.push_audio(capability, connection.participant_id, pcm)
    else
      nil -> {:error, :unavailable}
      true -> {:error, :held}
      %{} -> {:error, :unavailable}
    end
  catch
    :exit, _reason -> {:error, :unavailable}
  end

  @spec interrupt(State.t()) :: {:ok, State.t()} | {:error, term()}
  def interrupt(%State{speech_to_speech_capability: nil} = state), do: {:ok, state}

  def interrupt(%State{} = state) do
    case Capability.interrupt(state.speech_to_speech_capability.pid) do
      {:ok, _played} -> {:ok, state}
      {:error, _reason} = error -> error
    end
  catch
    :exit, _reason -> {:error, :unavailable}
  end

  @spec hold(State.t()) :: State.t()
  def hold(%State{} = state), do: hold(state, :transfer)

  def hold(%State{speech_to_speech_capability: nil} = state, reason),
    do: STSSourceCutover.hold(state, reason)

  def hold(%State{} = state, reason) when reason in [:transfer, :policy] do
    state = STSSourceCutover.hold(state, reason)
    capability = state.speech_to_speech_capability.pid
    hold_result = Capability.hold(capability)

    cond do
      ActivityControl.mode(state) in ["external", "hybrid"] ->
        stop(state)

      reason == :transfer and hold_result == :ok ->
        retire_caller_epoch(state)

      true ->
        state |> cancel_pending_tools() |> retire_caller_epoch()
    end
  catch
    :exit, _reason ->
      if ActivityControl.mode(state) in ["external", "hybrid"],
        do: stop(state),
        else: state |> cancel_pending_tools() |> retire_caller_epoch()
  end

  @spec release(State.t()) :: State.t()
  def release(%State{speech_to_speech_capability: nil, source_cutover: nil} = state),
    do: state

  def release(
        %State{
          speech_to_speech_capability: %{input_epoch: epoch},
          source_cutover: nil
        } = state
      )
      when is_reference(epoch), do: state

  def release(%State{} = state) do
    case STSSourceCutover.release(state) do
      :not_applicable -> release_capability(state)
      state -> state
    end
  end

  defp release_capability(state) do
    epoch = make_ref()

    case release_input(state, epoch) do
      :ok ->
        %{
          state
          | speech_to_speech_capability:
              Map.put(state.speech_to_speech_capability, :input_epoch, epoch)
        }
        |> Tools.redeliver_pending()

      _unavailable ->
        retire_caller_epoch(state)
    end
  catch
    :exit, _reason -> retire_caller_epoch(state)
  end

  @doc false
  def release_input(state, epoch) do
    binding = state.speech_to_speech_capability

    case Map.get(state.connections, Map.get(binding, :connection_id)) do
      %{output_generation: generation} -> Capability.release(binding.pid, epoch, generation)
      _initial -> Capability.release(binding.pid, epoch)
    end
  end

  defp retire_caller_epoch(state) do
    %{
      state
      | speech_to_speech_capability:
          state.speech_to_speech_capability
          |> Map.put(:input_epoch, nil)
          |> Map.put(:activity_turn, nil),
        sts_caller_turns: %{}
    }
  end

  @spec stop(State.t()) :: State.t()
  def stop(%State{speech_to_speech_capability: nil} = state),
    do: %{state | speech_to_speech_recovery: nil}

  def stop(%State{} = state) do
    ToolStartup.cancel_timer(state)
    state = cancel_pending_tools(state)
    retire_sts_enforcer(state)

    if state.speech_to_speech_monitor,
      do: Process.demonitor(state.speech_to_speech_monitor, [:flush])

    _ =
      RoomCapabilitySupervisor.stop_capability(
        state.snapshot.incarnation_id,
        state.speech_to_speech_capability.pid
      )

    %{
      state
      | speech_to_speech_capability: nil,
        speech_to_speech_monitor: nil,
        speech_to_speech_ready?: false,
        speech_to_speech_recovery: nil,
        sts_turns: %{},
        sts_output_sequence: 0,
        sts_caller_turns: %{},
        sts_caller_sequence: 0,
        sts_tool_calls: %{},
        sts_tool_sequence: 0
    }
  catch
    :exit, _reason ->
      %{
        state
        | speech_to_speech_capability: nil,
          speech_to_speech_monitor: nil,
          speech_to_speech_ready?: false,
          speech_to_speech_recovery: nil,
          sts_turns: %{},
          sts_output_sequence: 0,
          sts_caller_turns: %{},
          sts_caller_sequence: 0,
          sts_tool_calls: %{},
          sts_tool_sequence: 0
      }
  end

  def source_disconnected(
        %State{speech_to_speech_capability: %{connection_id: connection_id}} = state,
        connection_id
      ),
      do: stop(state)

  def source_disconnected(
        %State{speech_to_speech_recovery: %{connection_id: connection_id}} = state,
        connection_id
      ),
      do: %{state | speech_to_speech_recovery: nil}

  def source_disconnected(%State{} = state, _connection_id), do: state

  def authorize_connection(%State{} = state, participant_id) do
    source? = Map.get(state.participant_roles, participant_id) == :human

    already_attached? =
      Enum.any?(state.connections, fn {_id, connection} ->
        connection.role == :human and connection.admission == :main
      end)

    if selected?(state) and source? and already_attached? do
      {:error,
       Error.new(:sts_source_already_attached, "Speech-to-speech permits one source connection.")}
    else
      :ok
    end
  end

  defp cancel_pending_tools(%State{sts_tool_calls: calls} = state) when map_size(calls) == 0,
    do: state

  defp cancel_pending_tools(%State{} = state) do
    capability = state.speech_to_speech_capability.pid

    Enum.reduce(state.sts_tool_calls, state, fn {call_ref, _pending}, state ->
      handle_tool_cancelled(state, capability, agent_participant(state), call_ref)
    end)
  end

  @doc """
  Starts the agent-owned STS allocation once its single human source connection
  is attached with an output sink. No-op when no STS runtime is planned, when
  the capability already exists, or when the connection has no sink yet.
  """
  @spec maybe_start(State.t(), map()) :: State.t()
  def maybe_start(%State{speech_to_speech_runtime: nil} = state, _connection), do: state

  def maybe_start(%State{speech_to_speech_capability: %{pid: pid}} = state, _connection)
      when is_pid(pid), do: state

  def maybe_start(%State{} = state, connection) when is_map(connection) do
    with true <- source_connection?(state, connection),
         %{output_sink: sink} when is_pid(sink) <- connection,
         %{speech_to_speech_runtime: runtime} when not is_nil(runtime) <- state,
         {:ok, {policy, revision}} <- allocation_policy(state),
         {:ok, started, runtime, deadline, tool_owner} <-
           start_allocation(state, connection, runtime, {policy, revision}) do
      state
      |> bind_capability(started, runtime.participant_id, runtime.activation_id)
      |> Map.put(:speech_to_speech_runtime, runtime)
      |> ToolStartup.bind(started, deadline, tool_owner)
      |> Map.update!(:speech_to_speech_capability, fn binding ->
        Map.merge(binding, %{
          connection_id: connection.attach_command.connection_id,
          connection: connection.pid,
          input_handle: STSInputHandle.new(connection.attach_command, connection.pid)
        })
      end)
      |> Map.put(:speech_to_speech_policy_revision, revision)
    else
      _unavailable -> state
    end
  end

  defp selected?(%{participant_transfer_runtime: %{plan: plan}}) do
    receiver = Map.fetch!(plan.participants, plan.entry_receiver)
    receiver.capabilities.speech_to_speech != nil
  end

  defp selected?(_state), do: false

  defp source_connection?(
         state,
         %{role: :human, admission: :main, attach_command: command} = connection
       ) do
    plan = state.participant_transfer_runtime.plan
    caller = Map.fetch!(plan.participants, plan.entry_caller)

    connection.participant_id == caller.participant_id and
      command.participant_id == caller.participant_id and
      command.tenant_id == state.snapshot.tenant_id and command.room_id == state.snapshot.room_id and
      command.incarnation_id == state.snapshot.incarnation_id and
      Map.get(state.connections, command.connection_id) == connection
  end

  defp source_connection?(_state, _connection), do: false

  @doc """
  Returns a validated current policy and revision. Missing or unavailable
  authority never grants an unrestricted allocation.
  """
  @spec allocation_policy(State.t()) ::
          {:ok, {term(), non_neg_integer()}} | {:error, :media_policy_unavailable}
  def allocation_policy(%State{media_policy_authority: nil}),
    do: {:error, :media_policy_unavailable}

  def allocation_policy(%State{} = state) do
    case Authority.snapshot(state.media_policy_authority) do
      %Snapshot{effective: effective, revision: revision} = snapshot ->
        if Snapshot.valid?(snapshot),
          do: {:ok, {effective, revision}},
          else: {:error, :media_policy_unavailable}

      _unexpected ->
        {:error, :media_policy_unavailable}
    end
  catch
    :exit, _reason -> {:error, :media_policy_unavailable}
  end

  @doc false
  def prepare_input(state, capability) do
    binding = state.speech_to_speech_capability
    handle = binding.input_handle

    with {:ok, format} <- Capability.input_format(capability),
         {:ok, ingress} <-
           Tree.start_input(capability,
             name: STSInputHandle.address(handle),
             source_connection: binding.connection,
             identity: handle.identity,
             agent_id: binding.participant_id,
             format: format
           ),
         :ok <- Capability.bind_input(capability, ingress),
         {:ok, %Snapshot{} = snapshot} <-
           Authority.register_connection_enforcers(
             state.media_policy_authority,
             [capability, ingress],
             binding.connection
           ),
         true <- Snapshot.valid?(snapshot) do
      state = %{
        state
        | speech_to_speech_ready?: true,
          speech_to_speech_policy_revision: snapshot.revision,
          speech_to_speech_capability: Map.put(binding, :ingress, ingress)
      }

      _ = STTAudioAdmission.synchronize(state, binding.connection_id)
      state
    else
      _rejected -> stop(state)
    end
  catch
    :exit, _reason -> stop(state)
  end

  defp retire_sts_enforcer(%State{
         media_policy_authority: authority,
         speech_to_speech_capability: %{pid: capability, connection: connection}
       })
       when is_pid(authority) do
    Authority.retire_connection_enforcers(authority, connection, [capability])
  catch
    :exit, _reason -> :ok
  end

  defp retire_sts_enforcer(_state), do: :ok

  defp start_allocation(state, connection, runtime, {effective, revision}) do
    deadline = ToolStartup.deadline(state, runtime)
    plan = state.participant_transfer_runtime.plan
    caller = Map.fetch!(plan.participants, plan.entry_caller)
    human_id = caller.participant_id

    caller_source =
      case Map.get(state.speech_to_text_runtime, human_id) do
        nil -> :sts
        _human_stt -> :human_stt
      end

    options =
      [
        owner: self(),
        activation_id: runtime.activation_id,
        guardrails: runtime.guardrails,
        remote_mcp: runtime.remote_mcp,
        tool_invocation_options: runtime.tool_invocation_options,
        mcp_initialization_deadline: deadline,
        room_history_barrier?: true,
        agent_id: runtime.participant_id,
        human_id: human_id,
        input_required?: true,
        opening_pending?: Vxpipe.CallEngine.RoomAuthority.FirstMessage.playing?(state),
        provider: runtime.provider,
        provider_private: runtime.provider_private,
        sink: connection.output_sink,
        output_generation: Map.get(connection, :output_generation, 0),
        frame_identity: %{
          tenant_id: state.snapshot.tenant_id,
          room_id: state.snapshot.room_id,
          incarnation_id: state.snapshot.incarnation_id,
          connection_id: connection.attach_command.connection_id,
          participant_id: human_id
        },
        caller_source: caller_source,
        policy: effective,
        policy_revision: revision,
        usage_context: usage_context(state, runtime)
      ] ++ output_stt_options(runtime)

    with {:ok, capability} <-
           RoomCapabilitySupervisor.start_speech_to_speech(state.snapshot.incarnation_id, options),
         do: ToolStartup.prepare(state, capability, runtime, deadline)
  end

  defp usage_context(state, runtime) do
    {provider_module, provider_options} = runtime.provider

    provider =
      case SpeechToSpeechRuntime.usage_identity(provider_module, provider_options) do
        {:ok, labels} ->
          case ProviderContext.new(name: labels[:name], model: labels[:model]) do
            {:ok, context} -> context
            {:error, _} -> %ProviderContext{name: "speech_to_speech"}
          end

        {:error, _reason} ->
          %ProviderContext{name: "speech_to_speech"}
      end

    [
      tenant_id: state.snapshot.tenant_id,
      call_id: runtime.call_id,
      room_id: state.snapshot.room_id,
      incarnation_id: state.snapshot.incarnation_id,
      participant_id: runtime.participant_id,
      activation_id: runtime.activation_id,
      provider: provider
    ]
  end

  defp output_stt_options(%{output_speech_to_text: nil}), do: []

  defp output_stt_options(%{output_speech_to_text: {module, options}} = runtime) do
    [
      output_stt: {module, options},
      output_stt_private: Map.get(runtime, :output_speech_to_text_private, [])
    ]
  end
end
