defmodule Vxpipe.CallEngine.ArchiveEndTest do
  use ExUnit.Case, async: true
  use Lynx.Case
  @moduletag :laws
  alias Vxpipe.CallEngine.Archive.Handoff

  laws "a missing room decision leaves the monitored reason unchanged" do
    law(startup(), expects: Handoff.resolve_reason(0, :room_start_failed) == :room_start_failed)
    law(unknown(), expects: Handoff.resolve_reason(0, :shutdown) == :shutdown)

    law(agent(fallback),
      expects: Handoff.resolve_reason(1, fallback) == {:shutdown, :agent_hangup}
    )
  end
end
