defmodule Vxpipe.Gateway.Telephony.ConnectionIdentityLawsTest do
  use ExUnit.Case, async: true
  use Lynx.Case

  alias Vxpipe.Gateway.Telephony.ConnectionIdentity

  @moduletag :laws

  # Inputs have already passed tenant and profile validation. An attempt can have
  # the same remote identifier as one on another connection.
  laws "telephony connection identity" do
    law(reject_stale_connection(attempt),
      expects: not ConnectionIdentity.same?(:web, attempt, :direct, attempt)
    )

    law(reject_stale_attempt(type),
      expects: not ConnectionIdentity.same?(type, :old, type, :new),
      proof: ~LEAN"""
      simp [«reject_stale_attempt:ensures/1», Elixir.Vxpipe.Gateway.Telephony.ConnectionIdentity.«same?/4», Erlang.erlang.«=:=/2»]
      rfl
      """
    )

    law(accept_current(type, attempt),
      expects: ConnectionIdentity.same?(type, attempt, type, attempt),
      proof: ~LEAN"""
      simp [«accept_current:ensures/2», Elixir.Vxpipe.Gateway.Telephony.ConnectionIdentity.«same?/4», Erlang.erlang.«=:=/2»]
      """
    )
  end
end
