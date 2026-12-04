defmodule Vxpipe.CallEngine.RoomAuthority.SpeechToSpeech.Allocation do
  @moduledoc false

  alias Vxpipe.CallEngine.{RoomCapabilitySupervisor, SpeechToSpeechRuntime}
  alias Vxpipe.CallEngine.Capability.SpeechToSpeech, as: Capability
  alias Vxpipe.CallEngine.Capability.SpeechToSpeech.Tree
  alias Vxpipe.CallEngine.RoomAuthority.{FirstMessage, SpeechToSpeech.ToolStartup}
  alias Vxpipe.CallEngine.Usage.ProviderContext

  def start_input(capability, binding) do
    with {:ok, format} <- Capability.input_format(capability),
         {:ok, ingress} <-
           Tree.start_input(capability,
             source_connection: binding.connection,
             identity: binding.input_handle.identity,
             agent_id: binding.participant_id,
             format: format
           ),
         :ok <- Capability.bind_input(capability, ingress),
         do: {:ok, ingress}
  end

  def start(state, connection, runtime, {effective, revision}, options \\ []) do
    deadline =
      Keyword.get_lazy(options, :deadline, fn -> ToolStartup.deadline(state, runtime) end)

    plan = state.participant_transfer_runtime.plan
    caller = Map.fetch!(plan.participants, plan.entry_caller)
    human_id = caller.participant_id

    caller_source =
      case Map.get(state.speech_to_text_runtime, human_id) do
        nil -> :sts
        _human_stt -> :human_stt
      end

    capability_options =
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
        private_destination?: Keyword.get(options, :private_destination?, false),
        opening_pending?: FirstMessage.playing?(state),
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
           RoomCapabilitySupervisor.start_speech_to_speech(
             state.snapshot.incarnation_id,
             capability_options
           ),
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
