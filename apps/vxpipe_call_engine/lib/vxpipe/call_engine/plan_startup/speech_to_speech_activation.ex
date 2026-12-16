defmodule Vxpipe.CallEngine.PlanStartup.SpeechToSpeechActivation do
  @moduledoc false

  alias Vxpipe.AgentRuntime.ToolRegistry
  alias Vxpipe.CallEngine.DataRequest.Access
  alias Vxpipe.CallEngine.AgentRuntime.ToolDescriptors
  alias Vxpipe.CallEngine.PlanStartup.AgentActivation
  alias Vxpipe.CallEngine.RemoteMCP.Activation, as: RemoteActivation

  @derive {Inspect, only: []}
  @enforce_keys [:system_prompt, :tools]
  defstruct @enforce_keys ++ [fixed_opening: nil]

  def resolve(plan, participant, options) do
    with :ok <- native_tools_supported(participant.tools),
         {:ok, prompt} <-
           Vxpipe.AgentRuntime.Protocol.instructions(
             Vxpipe.CallEngine.ResolvedCallPlan.agent_protocol(plan),
             participant.prompt,
             :speech_to_speech
           ),
         true <- byte_size(prompt) <= 65_536 and String.valid?(prompt),
         true <- map_size(participant.tools) <= 64,
         {:ok, variables} <-
           AgentActivation.variable_binding(
             plan,
             participant,
             Keyword.delete(options, :validation_only)
           ),
         {:ok, tools, registry} <- prepare_tools(participant.tools, variables, plan) do
      if length(tools) <= 64 and :erlang.external_size({prompt, tools}) <= 131_072 do
        {:ok,
         %__MODULE__{
           system_prompt: prompt,
           tools: tools,
           fixed_opening: fixed_opening(participant)
         }, registry}
      else
        {:error, :invalid_configuration}
      end
    else
      _invalid -> {:error, :invalid_configuration}
    end
  rescue
    _exception -> {:error, :invalid_configuration}
  end

  def registry(plan, participant, options, remote_owner) when is_pid(remote_owner) do
    with :ok <- native_tools_supported(participant.tools),
         {:ok, variables} <- AgentActivation.variable_binding(plan, participant, options),
         {:ok, descriptors} <- ToolDescriptors.compile(participant.tools, variables, remote_owner),
         do: ToolRegistry.new(Access.bind(descriptors, Access.protected_tools(plan)))
  end

  def remote_mcp(_participant, nil, _options), do: nil

  def remote_mcp(participant, integrations, options) do
    [
      tools: participant.tools,
      integrations: integrations,
      connection_provider: Keyword.get(options, :remote_mcp_connection_provider),
      protocol: Keyword.get(options, :remote_mcp_protocol_client)
    ]
    |> Enum.reject(fn {_key, value} -> is_nil(value) end)
  end

  defp fixed_opening(%{first_message: :fixed, first_message_text: text}), do: text
  defp fixed_opening(_participant), do: nil

  defp native_tools_supported(tools) do
    if Enum.any?(tools, fn
         {_name, %{type: :platform, action: Vxpipe.CallEngine.Tool.Idle}} -> true
         _other -> false
       end),
       do: {:error, :invalid_configuration},
       else: :ok
  end

  defp prepare_tools(bindings, variables, plan) do
    if RemoteActivation.selected?(bindings) do
      with {:ok, tools} <- ToolDescriptors.project(bindings, variables), do: {:ok, tools, nil}
    else
      with {:ok, descriptors} <- ToolDescriptors.compile(bindings, variables),
           {:ok, registry} <-
             ToolRegistry.new(Access.bind(descriptors, Access.protected_tools(plan))) do
        {:ok, Enum.map(descriptors, &Map.take(&1, [:name, :description, :input_schema])),
         registry}
      end
    end
  end
end
