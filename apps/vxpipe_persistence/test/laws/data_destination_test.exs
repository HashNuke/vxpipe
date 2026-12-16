defmodule Vxpipe.Persistence.DataDestinationLawsTest do
  use ExUnit.Case, async: true
  use Lynx.Case
  alias Vxpipe.Persistence.DataDestinationStore
  @moduletag :laws

  # SQL selects one active destination and its tenant by the unique digest.
  laws "a missing or revoked callback token grants no destination" do
    law(missing(), expects: DataDestinationStore.callback(nil) == {:error, :unauthorized})
  end

  # Database tests cover the active tenant lookup that supplies the current pin.
  laws "sign only for the exact prepared destination" do
    law(stale(a, b),
      requires: a !== b,
      expects: DataDestinationStore.matches_pin?(a, b) == false,
      proof: ~LEAN"""
      simp [«stale:requires/2», «stale:ensures/2», Elixir.Vxpipe.Persistence.DataDestinationStore.«matches_pin?/2», Erlang.erlang.«=/=/2», Erlang.erlang.«=:=/2», Erlang.erlang.«==/2», Lynx.Term.true, Lynx.Term.false] at *
      exact requires
      """
    )

    law(current(a),
      expects: DataDestinationStore.matches_pin?(a, a),
      proof: ~LEAN"""
      simp [«current:ensures/1», Elixir.Vxpipe.Persistence.DataDestinationStore.«matches_pin?/2», Erlang.erlang.«=:=/2»]
      """
    )
  end
end
