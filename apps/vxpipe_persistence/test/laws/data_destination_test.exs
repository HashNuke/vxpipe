defmodule Vxpipe.Persistence.DataDestinationLawsTest do
  use ExUnit.Case, async: true
  use Lynx.Case
  alias Vxpipe.Persistence.DataDestinationStore
  alias Vxpipe.Persistence.DataDestinationCleanup
  @moduletag :laws

  # The repository supplies membership in saved/published and live call URL sets.
  laws "retirement requires both sets to release a URL" do
    law(live(),
      expects: DataDestinationCleanup.unused?(false, true) == false,
      proof: ~LEAN"""
      rfl
      """
    )

    law(saved(),
      expects: DataDestinationCleanup.unused?(true, false) == false,
      proof: ~LEAN"""
      rfl
      """
    )

    law(unused(),
      expects: DataDestinationCleanup.unused?(false, false),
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
