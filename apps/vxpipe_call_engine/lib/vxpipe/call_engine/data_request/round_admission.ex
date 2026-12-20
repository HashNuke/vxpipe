defmodule Vxpipe.CallEngine.DataRequest.RoundAdmission do
  @moduledoc "Keeps a lookup separate from caller-facing speech before either has effects."
  @behaviour Vxpipe.AgentRuntime.RoundAdmission

  alias Vxpipe.AgentRuntime.{RoundAdmission, RoundCandidate, ToolDescriptor, ToolRegistry}
  alias Vxpipe.CallEngine.Tool.{DataRequest, InvocationBinding}

  @feedback [
    "No lookup started. Answer the caller or clarify their request without claiming a check is underway. Wait for the caller's answer."
  ]

  def wrap(tools, admission) do
    if Enum.any?(tools, &lookup?/1), do: {__MODULE__, admission}, else: admission
  end

  defp lookup?(%ToolDescriptor{binding: %InvocationBinding{handler: {:platform, DataRequest}}}),
    do: true

  defp lookup?(_), do: false

  @impl true
  def admit(%RoundCandidate{} = candidate, context, admission) do
    # A reply-only continuation has an empty registry even if the activation
    # normally offers the lookup. Leave unadvertised tools to normal validation.
    actions = Enum.map(candidate.tool_calls, &action(&1, context.tool_registry))

    if mixed?(candidate.speech?, :announcement in actions, :lookup in actions) do
      # Use the existing bounded, tool-free repair. Never submit the proposed
      # batch or play an offer that promises an unstarted lookup.
      {:repair, %{messages: @feedback, failures: [%{event: :data_request, messages: @feedback}]}}
    else
      RoundAdmission.admit(admission, candidate, context)
    end
  end

  defp action(call, registry) do
    with {:ok, %ToolDescriptor{binding: %InvocationBinding{} = binding} = descriptor} <-
           ToolRegistry.resolve(registry, call.name, call.arguments, :admission) do
      cond do
        lookup?(descriptor) -> :lookup
        InvocationBinding.announced_action?(binding, call.arguments) -> :announcement
        true -> :other
      end
    else
      _ -> :other
    end
  end

  @doc false
  def mixed?(speech?, announcement?, lookup?), do: (speech? or announcement?) and lookup?
end
