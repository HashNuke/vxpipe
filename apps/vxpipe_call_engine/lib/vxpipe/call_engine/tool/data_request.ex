defmodule Vxpipe.CallEngine.Tool.DataRequest do
  @moduledoc false
  @behaviour Vxpipe.CallEngine.Tool

  alias Vxpipe.CallEngine.Tool.{Context, Definition}

  @impl true
  def definition do
    %Definition{
      name: "data_request",
      description:
        "Request updated call data from the configured application. Continue the conversation while awaiting a response.",
      parameters: %{"type" => "object", "properties" => %{}, "additionalProperties" => false}
    }
  end

  @impl true
  def execute(args, %Context{}) when map_size(args) == 0, do: {:error, :data_request_unavailable}
  def execute(_, %Context{}), do: {:error, :invalid_arguments}
end
