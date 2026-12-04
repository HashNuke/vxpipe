defmodule Vxpipe.Console.FlowRevisionJSON do
  @moduledoc false

  defdelegate render(revision), to: Vxpipe.Gateway.FlowJSON, as: :revision
end
