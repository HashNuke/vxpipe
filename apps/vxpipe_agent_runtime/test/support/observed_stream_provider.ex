defmodule Vxpipe.AgentRuntime.ObservedStreamProvider do
  @moduledoc false
  @behaviour Vxpipe.AgentRuntime.ModelProvider
  alias Vxpipe.AgentRuntime.Provider.ReqLLM

  @impl true
  def supports_protocol?({config, _observer}, protocol, tools),
    do: ReqLLM.supports_protocol?(config, protocol, tools)

  @impl true
  def generate({config, _observer}, request), do: ReqLLM.generate(config, request)

  @impl true
  def stream({config, observer}, request, emit) do
    ReqLLM.stream(config, request, fn delta ->
      send(observer, {:provider_stream_delta, request.correlation.request_id})
      emit.(delta)
    end)
  end
end
