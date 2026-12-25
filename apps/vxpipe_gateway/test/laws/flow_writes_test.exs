defmodule Vxpipe.Gateway.HTTP.FlowWritesLawsTest do
  use ExUnit.Case, async: true
  use Lynx.Case

  alias Vxpipe.Gateway.HTTP.FlowWrites

  @moduletag :laws
  # The HTTP adapter removes only the operation's permitted revision and writer metadata.
  laws "only a canonical definition object may reach a save" do
    law(canonical(),
      expects:
        FlowWrites.definition(%{"flow_definition" => %{"name" => "Demo"}}) ==
          {:ok, %{"name" => "Demo"}}
    )

    law(missing(), expects: FlowWrites.definition(%{}) == :error)
    law(malformed(), expects: FlowWrites.definition(%{"flow_definition" => []}) == :error)
    law(legacy(), expects: FlowWrites.definition(%{"source" => %{}}) == :error)

    law(mixed(),
      expects: FlowWrites.definition(%{"flow_definition" => %{}, "source" => %{}}) == :error
    )
  end
end
