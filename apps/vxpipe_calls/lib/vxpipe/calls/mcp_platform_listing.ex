defmodule Vxpipe.Calls.MCPPlatformListing do
  @moduledoc """
  Single trusted boundary for platform listing references.

  Platform scope is custom endpoints only. Tenant directory/listing references
  are rejected for `:platform` without invoking any tenant resolver or directory
  fetcher. Tenant owners keep the existing directory recipe setup as-is.
  """

  def check(:platform, %{"listing" => _}), do: {:error, :invalid_mcp_listing}
  def check(_owner, _input), do: :ok
end
