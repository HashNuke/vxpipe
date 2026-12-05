defmodule Vxpipe.Calls.Test.MCPRuntimeFixture do
  def resolve(context, tenant, id, generation) do
    port = {__MODULE__, context}

    Vxpipe.Calls.MCPTransportCredentials.resolve(
      [
        mcp_connection_repository: port,
        mcp_oauth_grant_repository: port,
        mcp_oauth_refresh: port,
        now: fn -> ~U[2026-11-06 12:00:00Z] end
      ],
      tenant,
      id,
      generation
    )
  end

  def run(_context, _tenant, operation), do: operation.()

  def run_owned({owner, _agent} = context, tenant, operation, session) do
    send(owner, {:renewal_owner, session})
    run(context, tenant, operation)
  end

  def refresh_owned({owner, _agent} = context, claim, session) do
    send(owner, {:exchange_owner, session})
    refresh(context, claim)
  end

  def resolve({owner, agent}, _tenant, _id) do
    send(owner, :resolved)
    {:ok, Agent.get(agent, & &1)}
  end

  def resolve_effective({owner, agent}, tenant, id) when is_binary(tenant) do
    send(owner, :resolved)
    saved = Agent.get(agent, & &1)

    if saved.connection.id == id and
         (saved.connection.tenant_key == :platform or saved.connection.tenant_key == tenant) do
      {:ok, saved}
    else
      {:error, :mcp_connection_not_found}
    end
  end

  def authorize_effective({observer, agent}, tenant, id, generation) do
    send(observer, {:mcp_authorize_effective, tenant, id, generation})
    connection = Agent.get(agent, & &1.connection)

    if connection.tenant_key in [tenant, :platform] and connection.id == id and
         connection.generation == generation and connection.status == "connected",
       do: :ok,
       else: {:error, :unavailable}
  end

  def list_effective({owner, agent}, tenant) when is_binary(tenant) do
    send(owner, :resolved)
    {:ok, [Agent.get(agent, & &1.connection)]}
  end

  def claim({_owner, agent}, _tenant, _id, _generation, revision),
    do:
      {:ok,
       %Vxpipe.Calls.ResolvedMCPRefresh{
         id: "claim",
         grant_revision: revision,
         secrets: Agent.get(agent, & &1.secrets)
       }}

  def refresh({owner, _agent}, _claim) do
    send(owner, :refreshed)
    {:ok, %{"access_token" => "new", "expires_at" => "2026-11-06T12:10:00Z"}}
  end

  def complete({_owner, agent}, _, _, _, _, tokens) do
    Agent.update(agent, fn saved -> %{saved | secrets: Map.merge(saved.secrets, tokens)} end)
    :ok
  end

  def fail(_, _, _, _, _), do: :ok

  def refresh_catalog({owner, agent}, tenant, id, generation, _freshness, attributes) do
    send(owner, {:catalog_refreshed, attributes})

    Agent.get_and_update(agent, fn saved ->
      if saved.connection.generation == generation and saved.connection.id == id and
           saved.connection.tenant_key == tenant do
        changed = %{saved | connection: Map.merge(saved.connection, attributes)}
        {{:ok, changed.connection}, changed}
      else
        {{:error, :stale_mcp_connection}, saved}
      end
    end)
  end
end
