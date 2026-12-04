defmodule Vxpipe.Console.Test.AdminRepository do
  @behaviour Vxpipe.Calls.AdminRepository

  @impl true
  def search_tenants(context, :all, "", limit, offset),
    do: list_tenants(context, limit, offset)

  @impl true
  def list_tenants({owner, result}, limit, offset) do
    send(owner, {:operator_tenants_requested, limit, offset})
    result
  end

  @impl true
  def list_flows({owner, result}, tenant_key, limit, offset) do
    send(owner, {:operator_flows_requested, tenant_key, limit, offset})
    result
  end

  @impl true
  def search_flows({owner, result}, tenant_key, query, limit, offset) do
    send(owner, {:flow_search, tenant_key, query, limit, offset})
    result
  end

  @impl true
  def list_calls({owner, result}, tenant_key, flow_id, limit, offset) do
    send(owner, {:operator_calls_requested, tenant_key, flow_id, limit, offset})
    result
  end

  @impl true
  def list_services({owner, result}, tenant_key) do
    send(owner, {:operator_services_requested, tenant_key})
    result
  end

  @impl true
  def fetch_call_context({owner, result}, tenant_key, call_id) do
    send(owner, {:operator_call_context_requested, tenant_key, call_id})
    result
  end
end
