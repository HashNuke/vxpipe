defmodule Vxpipe.CallEngine.Flow.ConnectionTypeLawsTest do
  use ExUnit.Case, async: true
  use Lynx.Case

  alias Vxpipe.CallEngine.Flow.ConnectionIntent
  @moduletag :laws

  # Validation restricts the optional type to "sip". The service registry
  # supplies an already resolved, canonical connection type.
  laws "Flow service type constraints" do
    law(wrong_login(a, b),
      requires: a !== b,
      expects: ConnectionIntent.matches_login?(a, b) == false,
      proof: ~LEAN"""
      simp [«wrong_login:requires/2», «wrong_login:ensures/2», Elixir.Vxpipe.CallEngine.Flow.ConnectionIntent.«matches_login?/2», Erlang.erlang.«=/=/2», Erlang.erlang.«=:=/2», Erlang.erlang.«==/2», Lynx.Term.true, Lynx.Term.false] at *
      exact requires
      """
    )

    law(same_login(a),
      expects: ConnectionIntent.matches_login?(a, a),
      proof: ~LEAN"""
      simp [«same_login:ensures/1», Elixir.Vxpipe.CallEngine.Flow.ConnectionIntent.«matches_login?/2», Erlang.erlang.«=:=/2»]
      """
    )

    law(reject_fallback(), expects: not ConnectionIntent.accepts_type?("sip", "call_control"))
    law(allow_sip(), expects: ConnectionIntent.accepts_type?("sip", "sip"))
    law(unconstrained(type), expects: ConnectionIntent.accepts_type?(nil, type))
  end
end
