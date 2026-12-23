defmodule Vxpipe.Persistence.RoomEndTest do
  use ExUnit.Case, async: true
  use Lynx.Case
  @moduletag :laws
  alias Vxpipe.Persistence.CallEndProjection

  laws "only known room outcomes become terminal reasons" do
    law(unknown(), expects: CallEndProjection.terminal_reason("shutdown") == nil)
    law(remote(), expects: CallEndProjection.terminal_reason("remote_hangup") == :remote_hangup)
    law(agent(), expects: CallEndProjection.terminal_reason("agent_hangup") == :agent_hangup)

    law(limit(),
      expects:
        CallEndProjection.terminal_reason("maximum_duration_reached") == :maximum_duration_reached
    )
  end
end
