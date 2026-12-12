defmodule Vxpipe.CallEngine.Laws.IdentityTest do
  use ExUnit.Case
  use Lynx.Case

  alias Vxpipe.CallEngine.{ParticipantSupervisor, ProcessNames}

  @moduletag :laws

  laws "participant identity" do
    law(key_identity(adapter, key),
      expects: ProcessNames.key({:via, adapter, key}) === key,
      proof: ~LEAN"""
      simp [«key_identity:ensures/2», Elixir.Vxpipe.CallEngine.ProcessNames.«key/1»,
        Erlang.erlang.«=:=/2»]
      """
    )

    law(owner_scope(adapter, tenant, room, id, generation),
      expects:
        ParticipantSupervisor.scope({:via, adapter, {:participant, tenant, room, id, generation}}) ===
          {tenant, room},
      proof: ~LEAN"""
      simp [«owner_scope:ensures/5», Elixir.Vxpipe.CallEngine.ParticipantSupervisor.«scope/1»,
        Elixir.Vxpipe.CallEngine.ProcessNames.«key/1», Erlang.erlang.«=:=/2»]
      """
    )
  end
end
