defmodule Vxpipe.Console.CategoryCacheLawsTest do
  use ExUnit.Case, async: true
  use Lynx.Case

  @moduletag :laws

  # Model one authorized page before rate limiting. A missing or expired
  # entry is a miss. Runtime tests cover the clock and conditional requests.
  def fetch?(mode, freshness) do
    mode == :refresh or (mode == :browse and freshness == :miss)
  end

  laws "sidebar category reads" do
    law(connected_stays_local(freshness), expects: not fetch?(:cached, freshness))
    law(manual_refresh(freshness), expects: fetch?(:refresh, freshness))
    law(browse_hit(), expects: not fetch?(:browse, :fresh))
    law(browse_miss(), expects: fetch?(:browse, :miss))
  end
end
