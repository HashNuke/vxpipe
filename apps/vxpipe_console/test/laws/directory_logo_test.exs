defmodule Vxpipe.Console.DirectoryLogoTest do
  use ExUnit.Case, async: true
  use Lynx.Case

  @moduletag :laws

  # Only a published key and format can trigger a remote image load. A definition's
  # source URL is never a fallback. The UI tests cover image errors and retries.
  def remote?(published, failed, _source), do: published and not failed

  laws "directory artwork selection" do
    law(stored(), expects: remote?(true, false, false))
    law(omitted(), expects: not remote?(false, false, true))
    law(offline(source), expects: not remote?(true, true, source))
  end
end
