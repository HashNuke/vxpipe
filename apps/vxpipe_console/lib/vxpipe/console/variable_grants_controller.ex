defmodule Vxpipe.Console.VariableGrantsController do
  @moduledoc "Session-only permissions for ordinary API updates to call variables."
  use Phoenix.Controller, formats: [:json]
  alias Vxpipe.Calls.DataDestinations

  def index(%{path_params: %{"id" => key}} = conn, _),
    do: perform(conn, {:grants, key})

  def update(
        %{
          path_params: %{"id" => key, "flow_id" => flow},
          body_params: %{"fields" => fields} = body
        } = conn,
        _
      )
      when map_size(body) == 1 and is_map(fields),
      do: perform(conn, {:grant, key, flow, fields})

  def update(conn, _), do: error(conn, :invalid_grant)

  defp perform(%{query_string: "", path_params: %{"tenant_key" => tenant}} = conn, command) do
    case DataDestinations.manage(conn.assigns.user_principal, tenant, command) do
      {:ok, rows} when is_list(rows) -> json(conn, %{grants: rows})
      :ok -> send_resp(conn, 204, "")
      {:error, reason} -> error(conn, reason)
    end
  rescue
    _ -> error(conn, :unavailable)
  catch
    :exit, _ -> error(conn, :unavailable)
  end

  defp perform(conn, _), do: error(conn, :invalid_grant)

  @errors %{forbidden: 403, invalid_grant: 422}
  defp error(conn, reason) when is_map_key(@errors, reason),
    do: conn |> put_status(Map.fetch!(@errors, reason)) |> json(%{error: %{code: reason}})

  defp error(conn, _), do: conn |> put_status(503) |> json(%{error: %{code: "unavailable"}})
end
