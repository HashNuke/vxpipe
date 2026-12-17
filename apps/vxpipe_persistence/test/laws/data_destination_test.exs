defmodule Vxpipe.Persistence.DataDestinationLawsTest do
  use ExUnit.Case, async: true
  use Lynx.Case
  alias Vxpipe.Persistence.DataDestinationStore
  alias Vxpipe.Persistence.DataDestinationRetirement
  @moduletag :laws

  # SQL supplies membership in current drafts/publications and presence of retired_at.
  laws "only losing the last reference starts a grace period" do
    law(referenced(),
      expects: DataDestinationRetirement.action(true, false) == :keep,
      proof: ~LEAN"""
      rfl
      """
    )

    law(reused(),
      expects: DataDestinationRetirement.action(true, true) == :restore,
      proof: ~LEAN"""
      rfl
      """
    )

    law(unused(),
      expects: DataDestinationRetirement.action(false, false) == :retire,
      proof: ~LEAN"""
      rfl
      """
    )

    law(already_marked(),
      expects: DataDestinationRetirement.action(false, true) == :keep,
      proof: ~LEAN"""
      rfl
      """
    )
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
