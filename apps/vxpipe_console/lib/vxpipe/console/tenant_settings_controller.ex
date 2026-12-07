defmodule Vxpipe.Console.TenantSettingsController do
  @moduledoc false

  use Phoenix.Controller, formats: [:json]

  alias Vxpipe.Calls.TenantSettings

  def show(conn, %{"tenant_key" => key}) do
    respond(conn, TenantSettings.fetch(conn.assigns.user_principal, key))
  end

  def update(conn, %{"tenant_key" => key} = params) do
    respond(
      conn,
      TenantSettings.update(conn.assigns.user_principal, key, params["name"], params["timezone"])
    )
  end

  defp respond(conn, {:ok, tenant}),
    do: json(conn, %{tenant: Map.take(tenant, [:name, :key, :timezone])})

  defp respond(conn, {:error, reason}) do
    status =
      case reason do
        :forbidden -> 403
        :tenant_not_found -> 404
        validation when validation in [:invalid_tenant_name, :invalid_timezone] -> 422
        _ -> 503
      end

    conn |> put_status(status) |> json(%{error: %{code: reason}})
  end
end
