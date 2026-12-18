defmodule Vxpipe.Calls.ProbeReservation do
  @moduledoc "Checks a private PBX route without creating or dialing a call."
  alias Vxpipe.CallEngine.Telephony.AsteriskAccount
  alias Vxpipe.Calls.{Flows, PreparedCallFactory, ProbePolicy}

  def preview(actor, profile, options) do
    tenant = actor.tenant_key
    id = profile["participant"]

    with true <- AsteriskAccount.valid_id?(id),
         true <- AsteriskAccount.extension?(profile["sip_extension"]),
         {:ok, route} <-
           Flows.resolve_telephony_route(
             {:tenant, tenant},
             AsteriskAccount.service(id),
             id,
             options
           ),
         true <-
           route.flow_id == profile["flow_id"] and route.flow_revision == profile["revision"],
         {:ok, revision} <- Flows.fetch(tenant, route.flow_id, route.flow_revision, options),
         {:ok, call} <- PreparedCallFactory.build(revision, %{}, :telephony, options),
         :ok <- ProbePolicy.check(actor, id, call.plan, profile) do
      {:ok, call}
    else
      _ -> {:error, :probe_denied}
    end
  end
end
