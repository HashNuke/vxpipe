defmodule Vxpipe.Console.AdminCallsController do
  @moduledoc false

  use Phoenix.Controller, formats: [:json]

  alias Vxpipe.Console.AdminPageParameter

  def index(conn, %{"tenant_key" => tenant_key} = params) do
    with {:ok, page} <- AdminPageParameter.parse(params),
         {:ok, flow_id} <- flow_filter(params),
         {:ok, call_page} <-
           Vxpipe.Calls.list_operator_calls(
             conn.assigns.user_principal,
             tenant_key,
             page: page,
             flow_id: flow_id
           ) do
      json(conn, %{
        tenant: tenant_json(call_page.tenant),
        flows: Enum.map(call_page.flows, &flow_json/1),
        flows_truncated: call_page.flows_truncated,
        selected_flow_id: call_page.selected_flow_id,
        calls: Enum.map(call_page.calls, &Vxpipe.Console.CallDirectoryPayload.call/1),
        pagination: %{
          page: call_page.page,
          page_size: call_page.page_size,
          total: call_page.total,
          total_pages: call_page.total_pages
        }
      })
    else
      {:error, reason} when reason in [:tenant_not_found, :flow_not_found] ->
        conn |> put_status(404) |> json(%{error: %{code: "call_directory_not_found"}})

      {:error, :invalid_call_directory_request} ->
        conn |> put_status(422) |> json(%{error: %{code: "invalid_filter"}})

      {:error, reason} when reason in [:invalid_page, :call_page_out_of_range] ->
        conn |> put_status(422) |> json(%{error: %{code: "invalid_page"}})

      {:error, _reason} ->
        conn |> put_status(503) |> json(%{error: %{code: "call_directory_unavailable"}})
    end
  end

  def flow_options(conn, %{"tenant_key" => tenant_key} = params) do
    with {:ok, page} <- AdminPageParameter.parse(params),
         {:ok, {options, has_more}} <-
           Vxpipe.Calls.FlowSearch.search(
             conn.assigns.user_principal,
             tenant_key,
             Map.get(params, "q", ""),
             page
           ) do
      json(conn, %{options: Enum.map(options, &flow_json/1), has_more: has_more})
    else
      {:error, reason} when reason in [:invalid_search, :invalid_page] ->
        conn |> put_status(422) |> json(%{error: %{code: "invalid_search"}})

      {:error, reason} when reason in [:tenant_not_found, :forbidden, :invalid_tenant_key] ->
        conn |> put_status(404) |> json(%{error: %{code: "tenant_not_found"}})

      {:error, _reason} ->
        conn |> put_status(503) |> json(%{error: %{code: "flow_search_unavailable"}})
    end
  end

  defp flow_filter(params) do
    case Map.get(params, "flow_id") do
      nil ->
        {:ok, nil}

      value when is_binary(value) and byte_size(value) > 0 and byte_size(value) <= 256 ->
        {:ok, value}

      _invalid ->
        {:error, :invalid_call_directory_request}
    end
  end

  defp flow_json(flow), do: %{id: flow.id, name: flow.name}

  defp tenant_json(tenant), do: %{key: tenant.key, name: tenant.name, timezone: tenant.timezone}
end
