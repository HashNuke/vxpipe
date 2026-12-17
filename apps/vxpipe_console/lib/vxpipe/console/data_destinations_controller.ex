defmodule Vxpipe.Console.DataDestinationsController do
  @moduledoc "Session-only management of a tenant’s data request webhook credentials."
  use Phoenix.Controller, formats: [:json]
  alias Vxpipe.Calls.DataDestinations

  def index(conn, _), do: perform(conn, :list)

  def create(%{body_params: %{"url" => url} = body} = conn, _)
      when map_size(body) == 1, do: perform(conn, {:create, url})

  def create(conn, _), do: error(conn, :invalid_destination)
  def rotate(conn, _), do: change(conn, :rotate)
  def verification(conn, _), do: perform(conn, :verification)
  def rotate_signing(conn, _), do: change_signing(conn, :rotate_signing)
  def retire_signing(conn, _), do: change_signing(conn, :retire_signing)
  def delete(conn, _), do: change(conn, :disable)

  defp change_signing(%{body_params: %{"version" => version} = body} = conn, operation)
       when map_size(body) == 1 and is_integer(version) and version > 0,
       do: perform(conn, {operation, version})

  defp change_signing(conn, _), do: error(conn, :invalid_destination)

  defp change(%{body_params: body, path_params: %{"id" => id}} = conn, operation)
       when map_size(body) == 0, do: perform(conn, {operation, id})

  defp change(conn, _), do: error(conn, :invalid_destination)

  defp perform(%{query_string: "", path_params: %{"tenant_key" => tenant}} = conn, command) do
    case DataDestinations.manage(conn.assigns.user_principal, tenant, command) do
      {:ok, rows} when command == :list and is_list(rows) ->
        json(conn, %{destinations: Enum.map(rows, &Map.take(&1, [:id, :url]))})

      {:ok, %{id: id, public_keys: keys, version: version, callback_token: token}} ->
        case issuance(elem(command, 0)) do
          nil ->
            error(conn, :unavailable)

          status ->
            conn
            |> put_status(status)
            |> json(%{id: id, public_keys: keys, version: version, callback_token: token})
        end

      {:ok, %{public_keys: keys, version: version}} ->
        json(conn, %{public_keys: keys, version: version})

      :ok ->
        send_resp(conn, 204, "")

      {:error, reason} ->
        error(conn, reason)
    end
  rescue
    _ -> error(conn, :unavailable)
  catch
    :exit, _ -> error(conn, :unavailable)
  end

  defp perform(conn, _), do: error(conn, :invalid_destination)

  @doc false
  def issuance(:create), do: 201
  def issuance(:rotate), do: 200
  def issuance(_), do: nil

  @errors %{forbidden: 403, not_found: 404, invalid_destination: 422, destination_conflict: 409}
  defp error(conn, reason) when is_map_key(@errors, reason),
    do: conn |> put_status(Map.fetch!(@errors, reason)) |> json(%{error: %{code: reason}})

  defp error(conn, _), do: conn |> put_status(503) |> json(%{error: %{code: "unavailable"}})
end
