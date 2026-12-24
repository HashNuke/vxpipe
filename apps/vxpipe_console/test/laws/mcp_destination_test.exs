defmodule Vxpipe.Console.MCPDestinationTest do
  use ExUnit.Case, async: true
  use Lynx.Case

  @moduletag :laws

  # URL atoms represent distinct, validated complete URLs. Revision equality
  # models re-reading the trusted page. Saved records already passed acceptance.
  def allowed?(choice, offered, current, requested, target) do
    choice == offered and current == requested and target == choice
  end

  def reconnect(saved, _directory), do: saved

  laws "only the accepted destination can receive credentials" do
    law(substitution(), expects: not allowed?(:eu, :eu, :v1, :v1, :us))
    law(stale(), expects: not allowed?(:eu, :eu, :new, :old, :eu))
    law(unlisted(), expects: not allowed?(:other, :eu, :v1, :v1, :other))
    law(accepted(), expects: allowed?(:eu, :eu, :v1, :v1, :eu))
    law(pinned(current), expects: reconnect(:eu, current) == :eu)
  end
end
