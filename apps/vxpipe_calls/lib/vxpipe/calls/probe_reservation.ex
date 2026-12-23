defmodule Vxpipe.Calls.ProbeReservation do
  @moduledoc "Checks a private PBX route without creating or dialing a call."
  alias Vxpipe.CallEngine.Telephony.AsteriskAccount
  alias Vxpipe.Calls.{Flows, PreparedCallFactory, ProbePolicy}

  def preview(actor, profile, options) do
    tenant = actor.tenant_key
    id = profile["participant"]

    with true <- AsteriskAccount.valid_id?(id),
         true <- AsteriskAccount.extension?(profile["sip_extension"]),
         true <- registered_extension?(profile, tenant, id, options),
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

  defp registered_extension?(
         %{"sip_phone_entry" => _, "sip_extension" => extension},
         tenant,
         id,
         options
       ) do
    case Vxpipe.Calls.SIPAccounts.list(tenant, options) do
      {:ok, rows} -> Enum.any?(rows, &(&1.id == id and &1.extension == extension))
      _ -> false
    end
  end

  defp registered_extension?(_, _, _, _), do: true
end
