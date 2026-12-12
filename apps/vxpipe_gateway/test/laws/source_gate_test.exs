defmodule Vxpipe.Gateway.Telephony.SourceGateLawsTest do
  use ExUnit.Case, async: true
  use Lynx.Case

  alias Vxpipe.Gateway.Telephony.SourceGate

  @moduletag :laws

  laws "telephony source gate" do
    law(hold_closed(prior, epoch),
      expects:
        {SourceGate.admitted?(SourceGate.hold(nil), epoch),
         SourceGate.admitted?(SourceGate.hold({:held, prior}), epoch),
         SourceGate.admitted?(SourceGate.hold({:active, prior}), epoch)} === {false, false, false}
    )

    law(arm_admits_self(gate, epoch),
      requires: is_reference(epoch),
      expects: SourceGate.admitted?(SourceGate.arm(gate, epoch), epoch),
      proof: ~LEAN"""
      cases epoch <;> simp [«arm_admits_self:requires/2», Erlang.erlang.«is_reference/1»] at requires
      simp [«arm_admits_self:ensures/2», Elixir.Vxpipe.Gateway.Telephony.SourceGate.«arm/2»,
        Elixir.Vxpipe.Gateway.Telephony.SourceGate.«admitted?/2»]
      """
    )

    law(arm_admits_only(gate, epoch, actual),
      requires: is_reference(epoch),
      expects: not SourceGate.admitted?(SourceGate.arm(gate, epoch), actual) or actual === epoch,
      proof: ~LEAN"""
      cases epoch <;> simp [«arm_admits_only:requires/3», Erlang.erlang.«is_reference/1»] at requires
      simp [«arm_admits_only:ensures/3», Elixir.Vxpipe.Gateway.Telephony.SourceGate.«arm/2»,
        Elixir.Vxpipe.Gateway.Telephony.SourceGate.«admitted?/2», Erlang.erlang.«=:=/2»]
      rename_i id
      by_cases h : actual = Lynx.Term.reference id <;> simp [h] <;> rfl
      """
    )

    law(arm_rejects_none(gate, epoch),
      requires: is_reference(epoch),
      expects: not SourceGate.admitted?(SourceGate.arm(gate, epoch), nil),
      proof: ~LEAN"""
      cases epoch <;> simp [«arm_rejects_none:requires/2», Erlang.erlang.«is_reference/1»] at requires
      simp [«arm_rejects_none:ensures/2», Elixir.Vxpipe.Gateway.Telephony.SourceGate.«arm/2»,
        Elixir.Vxpipe.Gateway.Telephony.SourceGate.«admitted?/2»]
      rfl
      """
    )

    law(stale_epoch_rejected(prior, epoch, old),
      requires: is_reference(epoch) and old !== epoch,
      expects:
        not SourceGate.admitted?(SourceGate.arm(SourceGate.hold(nil), epoch), old) and
          not SourceGate.admitted?(SourceGate.arm(SourceGate.hold({:held, prior}), epoch), old) and
          not SourceGate.admitted?(SourceGate.arm(SourceGate.hold({:active, prior}), epoch), old),
      proof: ~LEAN"""
      cases epoch <;> simp [«stale_epoch_rejected:requires/3», Erlang.erlang.«is_reference/1»,
        Erlang.erlang.«=/=/2»] at requires
      simp [«stale_epoch_rejected:ensures/3», Elixir.Vxpipe.Gateway.Telephony.SourceGate.«hold/1»,
        Elixir.Vxpipe.Gateway.Telephony.SourceGate.«arm/2»,
        Elixir.Vxpipe.Gateway.Telephony.SourceGate.«admitted?/2», Erlang.erlang.«=:=/2», requires]
      rfl
      """
    )

    law(hold_is_held(prior),
      expects:
        {SourceGate.held?(SourceGate.hold(nil)),
         SourceGate.held?(SourceGate.hold({:held, prior})),
         SourceGate.held?(SourceGate.hold({:active, prior}))} === {true, true, true}
    )

    law(arm_is_not_held(gate, epoch),
      requires: is_reference(epoch),
      expects: not SourceGate.held?(SourceGate.arm(gate, epoch)),
      proof: ~LEAN"""
      cases epoch <;> simp [«arm_is_not_held:requires/2», Erlang.erlang.«is_reference/1»] at requires
      simp [«arm_is_not_held:ensures/2», Elixir.Vxpipe.Gateway.Telephony.SourceGate.«arm/2»,
        Elixir.Vxpipe.Gateway.Telephony.SourceGate.«held?/1»]
      rfl
      """
    )

    law(new_admits(epoch), expects: SourceGate.admitted?(SourceGate.new(), epoch))

    law(new_is_not_held, expects: not SourceGate.held?(SourceGate.new()))
  end
end
