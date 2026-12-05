defmodule Vxpipe.Persistence.MCP.PlatformOwner do
  @moduledoc false

  # Platform ownership has no tenant row to lock. Serialize the short local
  # transaction that claims a connection identity or allocates an OAuth attempt.
  def lock(repo) do
    repo.query!("SELECT pg_advisory_xact_lock(764918322)", [], log: false, telemetry_event: nil)
    %{scope: "platform", key: :platform, id: nil}
  end
end
