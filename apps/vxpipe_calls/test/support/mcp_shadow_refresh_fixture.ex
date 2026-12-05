defmodule Vxpipe.Calls.Test.MCPShadowRefreshFixture do
  def resolve_effective({_observer, agent}, tenant, id) when is_binary(tenant) do
    state = Agent.get(agent, & &1)

    cond do
      state.override != nil and id == "platform-connection" ->
        {:error, :mcp_connection_not_found}

      state.override != nil and id == state.override.connection.id ->
        {:ok, state.override}

      id == state.platform.connection.id and
          (state.platform.connection.tenant_key == :platform or
             state.platform.connection.tenant_key == tenant) ->
        {:ok, state.platform}

      true ->
        {:error, :mcp_connection_not_found}
    end
  end

  def resolve({_observer, agent}, :platform, id) do
    state = Agent.get(agent, & &1)

    if state.platform.connection.id == id do
      {:ok, state.platform}
    else
      {:error, :mcp_connection_not_found}
    end
  end

  def resolve(context, tenant, id) when is_binary(tenant),
    do: resolve_effective(context, tenant, id)

  def claim({_observer, agent}, _tenant, _id, _generation, revision) do
    state = Agent.get(agent, & &1)

    {:ok,
     %Vxpipe.Calls.ResolvedMCPRefresh{
       id: "claim",
       grant_revision: revision,
       secrets: state.platform.secrets
     }}
  end

  def run({_observer, _agent}, _tenant, operation), do: operation.()

  def refresh({observer, agent}, _claim) do
    send(observer, :upstream_renewed)

    Agent.update(agent, fn state ->
      override = %Vxpipe.Calls.ResolvedMCPConnection{
        connection: %{
          id: "tenant-override",
          tenant_key: "AAAAAAAAAAAAAAAA",
          generation: 1,
          auth_method: "bearer",
          status: "connected",
          endpoint: "https://shared.example.test/mcp"
        },
        secrets: %{"token" => "override-token"}
      }

      platform = %{
        state.platform
        | secrets:
            state.platform.secrets
            |> Map.put("access_token", "new-platform")
            |> Map.put("expires_at", "2026-11-06T12:10:00Z")
      }

      %{state | platform: platform, override: override}
    end)

    {:ok, %{"access_token" => "new-platform", "expires_at" => "2026-11-06T12:10:00Z"}}
  end

  def complete({_observer, agent}, _, _, _, _, tokens) do
    Agent.update(agent, fn state ->
      %{state | platform: %{state.platform | secrets: Map.merge(state.platform.secrets, tokens)}}
    end)

    :ok
  end

  def fail(_, _, _, _, _), do: :ok
end
