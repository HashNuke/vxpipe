defmodule Vxpipe.CallEngine.Tool.GetDatetime do
  @moduledoc false

  @behaviour Vxpipe.CallEngine.Tool

  alias Vxpipe.CallEngine.Tool.CurrentTime

  @impl true
  def definition, do: %{CurrentTime.definition() | name: "get_datetime"}

  @impl true
  defdelegate execute(arguments, context), to: CurrentTime
end
