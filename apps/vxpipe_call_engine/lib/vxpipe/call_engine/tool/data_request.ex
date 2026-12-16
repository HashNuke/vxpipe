defmodule Vxpipe.CallEngine.Tool.DataRequest do
  @moduledoc false
  @behaviour Vxpipe.CallEngine.Tool

  alias Vxpipe.CallEngine.DataRequest.Attempt
  alias Vxpipe.CallEngine.Tool.{Context, Definition}

  @impl true
  def definition do
    %Definition{
      name: "data_request",
      description:
        "Ask the configured application for call data. Wait for the tool result before announcing a new attempt.",
      parameters: %{"type" => "object", "properties" => %{}, "additionalProperties" => false}
    }
  end

  # Only the fresh dispatch carries a cue. Replayed acknowledgements do
  # not authorize a second spoken announcement or expose the request ID.
  def result(%Attempt{retry?: retry?}), do: requested(retry?)
  def result(:requested), do: requested(nil)
  def result(:pending), do: %{"status" => "pending"}
  def result(:exhausted), do: %{"status" => "exhausted"}
  def result(:succeeded), do: %{"status" => "succeeded"}

  @doc false
  def requested(nil), do: %{"status" => "requested"}
  def requested(retry?), do: %{"status" => "requested", "retry" => retry?}

  @impl true
  def execute(args, %Context{} = context) when map_size(args) == 0,
    do: Vxpipe.CallEngine.DataRequest.Dispatch.request(context)

  def execute(_, %Context{}), do: {:error, :invalid_arguments}
end
