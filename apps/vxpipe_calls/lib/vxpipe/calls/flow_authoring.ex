defmodule Vxpipe.Calls.FlowAuthoring do
  @moduledoc "Principal-aware flow writes; platform runtime inheritance is not a tenant authoring grant."
  alias Vxpipe.Calls.{FlowAuthorization, Flows, Principal, UserAuthorization}
  alias Vxpipe.Identity.Principal, as: UserPrincipal

  def save(authority, tenant_key, flow_definition, options) do
    with {:ok, options} <- authorize(authority, tenant_key, options),
         :ok <- existing_target(tenant_key, options) do
      Flows.save(tenant_key, flow_definition, browser_options(authority, options))
    end
  end

  def validate(authority, tenant_key, flow_definition, options) do
    with {:ok, options} <- authorize(authority, tenant_key, options),
         :ok <- existing_target(tenant_key, options) do
      Flows.validate(tenant_key, flow_definition, browser_options(authority, options))
    end
  end

  def publish(authority, tenant_key, id, revision, options) do
    with {:ok, options} <- authorize(authority, tenant_key, options) do
      Flows.publish(tenant_key, id, revision, options)
    end
  end

  # A supplied ID is only a locator for an existing tenant-owned flow. Creation
  # leaves it unset so Flows allocates the database primary key internally.
  defp existing_target(tenant_key, options) do
    case Keyword.fetch(options, :flow_id) do
      :error ->
        :ok

      {:ok, id} ->
        with {:ok, _revision} <- Flows.fetch(tenant_key, id, 1, options), do: :ok
    end
  end

  # The Console flow editor authenticates as a browser-session user principal;
  # bearer API keys and MCP OAuth grants are raw authors. Only the browser
  # path is subject to stale-browser typed-mention protection in Flows, and
  # the flag is derived from the authority itself so callers cannot spoof it.
  defp browser_options(%UserPrincipal{credential_kind: :browser_session}, options),
    do: Keyword.put(options, :browser_authoring, true)

  defp browser_options(_authority, options), do: Keyword.delete(options, :browser_authoring)

  defp authorize(authority, tenant_key, options) do
    with :ok <- FlowAuthorization.authorize(authority, :write, tenant_key) do
      options = Keyword.put(options, :require_explicit_tts_voice, true)

      if tenant_services_only?(authority),
        do: {:ok, Keyword.put(options, :service_authoring_owner, {:tenant, tenant_key})},
        else: {:ok, Keyword.delete(options, :service_authoring_owner)}
    end
  end

  defp tenant_services_only?(%Principal{}), do: true

  defp tenant_services_only?(%UserPrincipal{} = principal),
    do: not UserAuthorization.platform_authoring_allowed?(principal)

  defp tenant_services_only?(_installation), do: false
end
