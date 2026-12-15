defmodule Vxpipe.Persistence.TelephonyLegQueryLawsTest do
  use ExUnit.Case, async: true
  use Lynx.Case

  alias Vxpipe.Persistence.TelephonyLegQuery
  @moduletag :laws

  # Claims already pass TelephonyAdmissionClaim.valid_service?/1. PostgreSQL
  # tests cover the call, tenant, service and stored column comparisons.
  laws "incoming telephony ownership" do
    # Managed cleanup runs only after the Gateway confirms teardown for
    # the bound room. The PostgreSQL test checks that stale acknowledgements
    # cannot reach the update and the original attempt remains replayable.
    law(cleanup_scope(),
      expects:
        TelephonyLegQuery.cleanup_filter(17, 29, "room") === [
          tenant_id: 17,
          call_id: 29,
          incarnation_id: "room",
          connection_type: "sip",
          state: "active"
        ]
    )

    law(direct_attempt(id),
      expects: TelephonyLegQuery.key("sip", id, nil) === {:direct, "sip", id},
      proof: ~LEAN"""
      simp [«direct_attempt:ensures/1», Elixir.Vxpipe.Persistence.TelephonyLegQuery.«key/3»,
        Erlang.erlang.«=:=/2»]
      try rfl
      """
    )

    law(webhook_leg(id),
      expects: TelephonyLegQuery.key(nil, nil, id) === {:web, id},
      proof: ~LEAN"""
      simp [«webhook_leg:ensures/1», Elixir.Vxpipe.Persistence.TelephonyLegQuery.«key/3»,
        Erlang.erlang.«=:=/2»]
      try rfl
      """
    )
  end
end
