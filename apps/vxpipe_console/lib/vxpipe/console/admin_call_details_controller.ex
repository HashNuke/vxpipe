defmodule Vxpipe.Console.AdminCallDetailsController do
  @moduledoc false

  use Phoenix.Controller, formats: [:json]

  alias Vxpipe.Console.{CallInspectionPresenter, CallInspectionQuery}

  def show(conn, %{"tenant_key" => tenant_key, "call_id" => call_id}) do
    authority = conn.assigns.user_principal

    case CallInspectionQuery.fetch(authority, tenant_key, call_id) do
      {:ok, context, result} ->
        respond(conn, :ok, %{
          tenant: %{key: context.tenant.key, name: context.tenant.name},
          flow: %{id: context.call.flow_id, name: context.call.flow_name},
          flow_revision: context.call.flow_revision,
          inspection: CallInspectionPresenter.present(result)
        })

      {:error, reason} when reason in [:tenant_not_found, :call_not_found] ->
        error(conn, :not_found, "call_not_found")

      {:error, reason}
      when reason in [:invalid_call_inspection_request, :invalid_archive_request] ->
        error(conn, :bad_request, "invalid_call_inspection")

      {:error, _reason} ->
        error(conn, :service_unavailable, "call_inspection_unavailable")
    end
  end

  defp error(conn, status, code), do: respond(conn, status, %{error: %{code: code}})

  defp respond(conn, status, body) do
    conn
    |> put_status(status)
    |> put_resp_header("cache-control", "private, no-store")
    |> json(body)
  end
end
