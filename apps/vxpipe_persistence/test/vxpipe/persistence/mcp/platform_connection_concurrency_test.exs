defmodule Vxpipe.Persistence.MCP.PlatformConnectionConcurrencyTest do
  use ExUnit.Case, async: false
  import Ecto.Query
  alias Ecto.Adapters.SQL.Sandbox
  alias Vxpipe.Persistence.{CredentialKeyring, Repo}
  alias Vxpipe.Persistence.MCP.ConnectionStore
  alias Vxpipe.Persistence.Schema.MCPConnection

  test "concurrent platform creates return one connection and its existing identity" do
    endpoint = "https://example.test/mcp/#{Ecto.UUID.generate()}"

    attributes = %{
      endpoint: endpoint,
      endpoint_identity: endpoint,
      server_name: "Shared",
      auth_method: "none",
      catalog: []
    }

    {:ok, keyring} =
      CredentialKeyring.new("fixture", %{"fixture" => :crypto.strong_rand_bytes(32)})

    context = [repo: Repo, keyring: keyring]

    on_exit(fn ->
      Sandbox.unboxed_run(Repo, fn ->
        Repo.delete_all(
          from(c in MCPConnection,
            where: is_nil(c.tenant_id) and c.endpoint_identity == ^endpoint
          )
        )
      end)
    end)

    results =
      1..8
      |> Task.async_stream(
        fn _ ->
          Sandbox.unboxed_run(Repo, fn ->
            ConnectionStore.create(context, :platform, attributes, %{})
          end)
        end, max_concurrency: 4, timeout: 15_000)
      |> Enum.to_list()

    assert [{:ok, {:ok, %{id: id}}}] = Enum.filter(results, &match?({:ok, {:ok, _}}, &1))
    assert 7 == Enum.count(results, &match?({:ok, {:error, {:mcp_connection_exists, ^id}}}, &1))
  end
end
