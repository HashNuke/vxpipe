defmodule Vxpipe.Console.AdminOnboardingController do
  @moduledoc false

  use Phoenix.Controller, formats: [:json]

  alias Vxpipe.Gateway.OAuth.Configuration

  def show(conn, %{"tenant_key" => key}) do
    respond(
      conn,
      Vxpipe.Calls.TenantSettings.fetch(conn.assigns.user_principal, key),
      "tenant_setup_unavailable"
    )
  end

  def ensure_demo_tenant(conn, _params) do
    respond(
      conn,
      Vxpipe.Calls.ensure_demo_tenant(conn.assigns.user_principal),
      "demo_tenant_unavailable"
    )
  end

  defp respond(conn, result, unavailable_code) do
    case result do
      {:error, :tenant_not_found} ->
        conn |> put_status(404) |> json(%{error: %{code: "tenant_not_found"}})

      {:ok, tenant} ->
        json(conn, %{
          mcp_endpoint: mcp_endpoint(),
          tenant: %{
            key: tenant.key,
            name: tenant.name,
            created_at: DateTime.to_iso8601(tenant.inserted_at)
          }
        })

      {:error, :forbidden} ->
        conn
        |> put_status(403)
        |> json(%{error: %{code: "forbidden"}})

      {:error, _reason} ->
        conn
        |> put_status(503)
        |> json(%{error: %{code: unavailable_code}})
    end
  end

  defp mcp_endpoint do
    options = Configuration.build(Application.get_env(:vxpipe_console, :oauth, []))

    case Configuration.resolve(options) do
      {:ok, %{enabled: true, resource: resource}} -> resource
      _ -> nil
    end
  end

  def complete(conn, params) do
    case Vxpipe.Calls.complete_demo_onboarding(conn.assigns.user_principal, params["tenant_key"]) do
      :ok -> send_resp(conn, 204, "")
      {:error, :not_found} -> send_resp(conn, 404, "")
      {:error, :invalid_tenant_key} -> send_resp(conn, 422, "")
      {:error, :forbidden} -> send_resp(conn, 403, "")
      {:error, _reason} -> send_resp(conn, 503, "")
    end
  end
end
