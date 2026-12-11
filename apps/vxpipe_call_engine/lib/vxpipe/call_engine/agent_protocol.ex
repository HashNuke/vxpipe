defmodule Vxpipe.CallEngine.AgentProtocol do
  @moduledoc "Pins a publication's instruction bundle and validates protocol-specific agent capabilities."

  alias Vxpipe.AgentRuntime.Protocol
  alias Vxpipe.CallEngine.{Error, ResolvedCallPlan}

  defdelegate capture(), to: Protocol

  @spec pin(ResolvedCallPlan.t(), map() | nil) :: {:ok, ResolvedCallPlan.t()} | {:error, term()}
  def pin(%ResolvedCallPlan{} = plan, snapshot) do
    with {:ok, snapshot} <- Protocol.resolve(snapshot),
         :ok <- idle_profiles(plan) do
      {:ok, Map.put(plan, :agent_protocol, snapshot)}
    end
  end

  defp idle_profiles(plan) do
    Enum.reduce_while(plan.participants, :ok, fn {_key, participant}, :ok ->
      idle? =
        Enum.any?(participant.tools, fn
          {_name, %{type: :platform, action: Vxpipe.CallEngine.Tool.Idle}} -> true
          _other -> false
        end)

      supported? =
        participant.kind == :agent and
          Vxpipe.CallEngine.Flow.CapabilityRequirements.planned_model_type(participant) == :llm and
          participant.capabilities.speech_to_speech == nil

      if idle? and not supported? do
        {:halt,
         {:error,
          Error.new(
            :unsupported_agent_protocol,
            "Native idle requires an LLM agent with the structured dialogue protocol.",
            details: %{"path" => ["participants", participant.flow_key, "tools"]}
          )}}
      else
        {:cont, :ok}
      end
    end)
  end
end
