defmodule Vxpipe.MCP.RuntimeAuthProviderTest do
  use ExUnit.Case, async: true

  alias Vxpipe.MCP.{
    Connection,
    ConnectionKey,
    Connections,
    HouseClient,
    HouseOptions,
    HouseRuntime,
    RuntimeAuthProvider
  }

  alias Vxpipe.MCP.Test.{RuntimeAuthFixture, SessionHost}

  defp config(result),
    do: %{
      tenant: "tenant",
      connection_id: "connection",
      generation: 1,
      auth_method: "oauth",
      endpoint: "https://mcp.example.test/mcp",
      resolver: {RuntimeAuthFixture, {self(), result}}
    }

  defp bearer_config(result),
    do: %{
      tenant: "tenant",
      connection_id: "connection",
      generation: 1,
      auth_method: "bearer",
      endpoint: "https://mcp.example.test/mcp",
      resolver: {RuntimeAuthFixture, {self(), result}}
    }

  defp connection_key(suffix) do
    {:ok, key} =
      ConnectionKey.new(
        scope: :tenant,
        tenant_id: "tenant",
        integration_id: "#{suffix}-#{System.unique_integer([:positive])}",
        credential_generation: "1"
      )

    key
  end

  defp house_connect(auth, endpoint, extra) do
    opts =
      [
        endpoint: endpoint,
        auth_provider: {RuntimeAuthProvider, auth},
        allowed_private_hosts: ["127.0.0.1"]
      ] ++ extra

    {:ok, %{endpoint: ^endpoint = normalized, connect: connect}} = HouseOptions.build(opts)
    {normalized, connect}
  end

  defp drain_resolved do
    receive do
      {:resolved, "tenant", "connection", 1} -> drain_resolved()
    after
      0 -> :ok
    end
  end

  test "restart descriptors allow only unbound providers with nonsecret resolver contexts" do
    for context <- [:configured, self(), make_ref(), {self(), {make_ref()}}] do
      {:ok, provider} =
        RuntimeAuthProvider.init(%{config(nil) | resolver: {RuntimeAuthFixture, context}})

      assert RuntimeAuthProvider.restart_descriptor?(provider, provider.endpoint)

      refute RuntimeAuthProvider.restart_descriptor?(
               %{provider | session: self()},
               provider.endpoint
             )

      refute RuntimeAuthProvider.restart_descriptor?(provider, "https://other.example.test/mcp")
    end

    for context <- [[token: "private"], %{token: "private"}, {self(), "private"}, fn -> :ok end] do
      {:ok, provider} =
        RuntimeAuthProvider.init(%{config(nil) | resolver: {RuntimeAuthFixture, context}})

      refute RuntimeAuthProvider.restart_descriptor?(provider, provider.endpoint)
    end
  end

  test "invalid restart descriptors return false without triggering credential exits" do
    {:ok, provider} =
      RuntimeAuthProvider.init(%{config(nil) | resolver: {RuntimeAuthFixture, :configured}})

    for invalid <- [
          %{provider | generation: 0},
          %{provider | auth_method: "unknown"},
          %{provider | endpoint: nil},
          %{provider | resolver: {:missing_resolver, :configured}}
        ] do
      refute RuntimeAuthProvider.restart_descriptor?(invalid, invalid.endpoint)
    end
  end

  test "a saved descriptor without a submission callback fails closed" do
    {:ok, state} =
      RuntimeAuthProvider.init(%{
        tenant: "tenant",
        connection_id: "connection",
        generation: 1,
        auth_method: "bearer",
        endpoint: "https://mcp.example.test/mcp",
        resolver:
          {Vxpipe.MCP.Test.RequestOnlyAuthFixture,
           {self(),
            {:ok,
             %{
               auth_method: "bearer",
               headers: [{"authorization", "Bearer synthetic-house-request"}]
             }}}}
      })

    assert {:error, :session_retired} = RuntimeAuthProvider.authorize_submission(state)
  end

  test "saved OAuth reuses its activation headers while cleanup checks its current grant" do
    request_headers = [
      {"authorization", "Bearer synthetic-house-activation"},
      {"x-workspace", "team"}
    ]

    configuration =
      config(%{
        request:
          {:ok,
           %{auth_method: "oauth", token: "synthetic-house-activation", headers: request_headers}},
        cleanup: {:ok, %{auth_method: "oauth", token: "synthetic-house-cleanup"}}
      })

    {:ok, descriptor} = RuntimeAuthProvider.init(configuration)

    {:ok, options} =
      Vxpipe.MCP.ClientOptions.build(
        endpoint: descriptor.endpoint,
        runtime_authentication: descriptor
      )

    {provider, ^descriptor} = Keyword.fetch!(options, :auth_provider)
    {:ok, snapshot} = provider.init(descriptor)
    assert_received {:resolved, "tenant", "connection", 1}

    {:ok, %{connect: connect}} =
      HouseOptions.build(Keyword.put(options, :auth_provider, {provider, snapshot}))

    request_fn = Keyword.fetch!(connect, :request_headers)
    cleanup_fn = Keyword.fetch!(connect, :cleanup_headers)

    for method <- ["POST", "GET"] do
      assert {:ok, ^request_headers} = request_fn.(%{http_method: method})
    end

    refute_received {:resolved, _, _, _}

    assert {:ok, [{"authorization", "Bearer synthetic-house-cleanup"}]} =
             cleanup_fn.(%{http_method: "DELETE"})

    assert_received {:cleanup_resolved, "tenant", "connection", 1}
  end

  test "current OAuth token is resolved for each request with pinned identity" do
    assert {:ok, state} =
             RuntimeAuthProvider.init(
               config({:ok, %{auth_method: "oauth", token: "synthetic-house-private"}})
             )

    assert {:ok, "synthetic-house-private", ^state} = RuntimeAuthProvider.get_token(state)
    assert_receive {:resolved, "tenant", "connection", 1}
    refute inspect(state) =~ "synthetic-house-private"

    assert {:error, :mcp_authorization_required, ^state} =
             RuntimeAuthProvider.handle_unauthorized("challenge", [], state)

    assert {:error, :mcp_authorization_required, ^state} =
             RuntimeAuthProvider.handle_forbidden("challenge", [], state)
  end

  test "cleanup uses only the non-renewing resolver and validates its pinned identity" do
    configuration =
      config(%{
        request: {:ok, %{auth_method: "oauth", token: "synthetic-house-renewed"}},
        cleanup: {:ok, %{auth_method: "oauth", token: "synthetic-house-current"}}
      })

    {:ok, state} = RuntimeAuthProvider.init(configuration)

    assert {:ok, [{"authorization", "Bearer synthetic-house-current"}], ^state} =
             RuntimeAuthProvider.get_cleanup_headers(state)

    assert_receive {:cleanup_resolved, "tenant", "connection", 1}
    refute_received {:resolved, _, _, _}

    for result <- [
          {:error, :oauth_reconnect_required},
          {:ok, %{auth_method: "oauth", token: "bad\r\nheader"}},
          {:ok,
           %{
             auth_method: "oauth",
             token: "synthetic-house-valid",
             endpoint: "https://other.example.test/mcp"
           }}
        ] do
      {:ok, state} = RuntimeAuthProvider.init(config(result))

      assert catch_exit(RuntimeAuthProvider.get_cleanup_headers(state)) ==
               :mcp_credentials_unavailable
    end
  end

  test "cleanup never falls back to a resolver that only supports ordinary requests" do
    configuration =
      config({:ok, %{auth_method: "oauth", token: "synthetic-house-must-not-resolve"}})

    {_module, context} = configuration.resolver
    configuration = %{configuration | resolver: {Vxpipe.MCP.Test.RequestOnlyAuthFixture, context}}
    {:ok, state} = RuntimeAuthProvider.init(configuration)

    assert catch_exit(RuntimeAuthProvider.get_cleanup_headers(state)) ==
             :mcp_credentials_unavailable

    refute_received {:resolved, _, _, _}
  end

  test "revoked runtime credentials fail House admission before DNS or wire submission" do
    owner = self()
    server = start_supervised!({Vxpipe.MCP.CheckHTTPFixture, owner: owner})
    endpoint = Vxpipe.MCP.CheckHTTPFixture.endpoint(server)
    host = SessionHost.start!()
    {:ok, auth} = RuntimeAuthProvider.init(bearer_config({:error, :revoked}))

    assert {:error, :connection_failed} =
             Connections.open_loopback_test(
               connection_key("house-auth-denied"),
               [endpoint: endpoint, runtime_authentication: auth],
               owner: host,
               runtime_options: [
                 dns_resolver: fn _, _ ->
                   send(owner, :house_auth_dns)
                   {:error, :unavailable}
                 end
               ]
             )

    assert_received {:resolved, "tenant", "connection", 1}
    refute_received {:cleanup_resolved, _, _, _}
    refute_received :house_auth_dns
    refute_received {:check_http, _, _}
  end

  test "revoked House cleanup denies retirement before DNS without renewing requests" do
    owner = self()
    server = start_supervised!({Vxpipe.MCP.CheckHTTPFixture, owner: owner})
    endpoint = Vxpipe.MCP.CheckHTTPFixture.endpoint(server)
    host = SessionHost.start!()

    {:ok, auth} =
      RuntimeAuthProvider.init(
        bearer_config(%{
          request:
            {:ok,
             %{
               auth_method: "bearer",
               headers: [{"authorization", "Bearer synthetic-house-request"}]
             }},
          cleanup: {:error, :revoked}
        })
      )

    assert {:ok, connection} =
             Connections.open_loopback_test(
               connection_key("house-cleanup-denied"),
               [endpoint: endpoint, runtime_authentication: auth],
               owner: host,
               runtime_options: [
                 dns_resolver: fn _, _ ->
                   send(owner, :house_cleanup_dns)
                   {:error, :unavailable}
                 end
               ]
             )

    assert_receive {:check_http, "initialize", _}
    assert_received {:resolved, "tenant", "connection", 1}
    drain_resolved()
    assert :ok = Connections.close(connection)
    assert_received {:cleanup_resolved, "tenant", "connection", 1}
    refute_received {:check_http, "DELETE", _}
    refute_received :house_cleanup_dns
  end

  test "House DELETE skips a renewal-required grant without DNS or wire retirement" do
    owner = self()
    server = start_supervised!({Vxpipe.MCP.CheckHTTPFixture, owner: owner})
    endpoint = Vxpipe.MCP.CheckHTTPFixture.endpoint(server)
    host = SessionHost.start!()

    {:ok, auth} =
      RuntimeAuthProvider.init(
        bearer_config(%{
          request:
            {:ok,
             %{
               auth_method: "bearer",
               headers: [{"authorization", "Bearer synthetic-house-renewed"}]
             }},
          cleanup: {:error, :oauth_reconnect_required}
        })
      )

    assert {:ok, connection} =
             Connections.open_loopback_test(
               connection_key("house-cleanup-renewal"),
               [endpoint: endpoint, runtime_authentication: auth],
               owner: host,
               runtime_options: [
                 dns_resolver: fn _, _ ->
                   send(owner, :house_renewal_dns)
                   {:error, :unavailable}
                 end
               ]
             )

    assert_receive {:check_http, "initialize", _}
    assert_received {:resolved, "tenant", "connection", 1}
    drain_resolved()
    assert :ok = Connections.close(connection)
    assert_received {:cleanup_resolved, "tenant", "connection", 1}
    refute_received {:check_http, "DELETE", _}
    refute_received :house_renewal_dns
  end

  test "House open precheck rejects revoked credentials before DNS on normal startup" do
    owner = self()
    {:ok, auth} = RuntimeAuthProvider.init(bearer_config({:error, :revoked}))

    {:ok, key} =
      ConnectionKey.new(
        scope: :tenant,
        tenant_id: "tenant",
        integration_id: "house-open-#{System.unique_integer([:positive])}",
        credential_generation: "1"
      )

    host = SessionHost.start!()

    assert {:error, :connection_failed} =
             Connections.open(
               key,
               [endpoint: "https://mcp.example.test/mcp", runtime_authentication: auth],
               owner: host,
               runtime_options: [
                 dns_resolver: fn _, _ ->
                   send(owner, :house_open_dns)
                   {:error, :unavailable}
                 end
               ]
             )

    assert_received {:resolved, "tenant", "connection", 1}
    refute_received :house_open_dns
  end

  for operation <- [:list, :stream, :close] do
    @tag operation: operation
    test "revoked credentials prevent DNS for #{operation} on an established session", %{
      operation: operation
    } do
      owner = self()
      tls = Vxpipe.MCP.SessionTLSFixture.config()
      plug = {Vxpipe.MCP.CheckHTTPFixture, [owner: owner]}
      server = start_supervised!({Vxpipe.MCP.SessionTLSFixture, {plug, tls}})
      {:ok, {_address, port}} = ThousandIsland.listener_info(server)
      endpoint = "https://mcp.invalid:#{port}/mcp"
      revoked = start_supervised!({Agent, fn -> false end})

      credentials = fn ->
        if Agent.get(revoked, & &1) do
          {:error, :revoked}
        else
          {:ok,
           %{
             auth_method: "bearer",
             endpoint: endpoint,
             headers: [{"authorization", "Bearer example"}]
           }}
        end
      end

      {:ok, auth} =
        RuntimeAuthProvider.init(%{bearer_config(credentials) | endpoint: endpoint})

      resolver = fn "mcp.invalid" ->
        if Agent.get(revoked, & &1), do: send(owner, :resolved_after_revocation)
        {:ok, [{127, 0, 0, 1}]}
      end

      {:ok, %{connect: options}} =
        HouseOptions.build(
          endpoint: endpoint,
          auth_provider: {RuntimeAuthProvider, auth},
          allowed_private_hosts: ["mcp.invalid"],
          dns_resolver: resolver
        )

      options =
        Keyword.update!(options, :network_policy, &Keyword.put(&1, :cacerts, tls[:cacerts]))

      assert {:ok, base} = McpHouse.Client.connect(endpoint, options)
      drain_resolved()
      Agent.update(revoked, fn _ -> true end)

      result =
        case operation do
          :list ->
            McpHouse.Client.list_tools(base)

          :stream ->
            {:ok, stream} = McpHouse.Client.open_session_stream(base)
            McpHouse.Client.await(stream, 2_000)

          :close ->
            McpHouse.Client.close(base)
        end

      assert {:error, _} = result
      event = if operation == :close, do: :cleanup_resolved, else: :resolved
      assert_received {^event, "tenant", "connection", 1}
      refute_received {:check_http, "tools/list", _}
      refute_received {:check_http, "DELETE", _}
      refute_received {:check_http_unexpected, "GET"}
      refute_received :resolved_after_revocation
    end
  end

  test "House cleanup without a non-renewing grant is denied before wire retirement" do
    {:ok, request_only} =
      Vxpipe.MCP.Test.RequestOnlyProvider.init(
        bearer_config(
          {:ok,
           %{
             auth_method: "bearer",
             headers: [{"authorization", "Bearer synthetic-house-renewed"}]
           }}
        )
      )

    {:ok, %{connect: connect}} =
      HouseOptions.build(
        endpoint: "https://mcp.example.test/mcp",
        auth_provider: {Vxpipe.MCP.Test.RequestOnlyProvider, request_only}
      )

    cleanup_fn = Keyword.fetch!(connect, :cleanup_headers)

    assert {:error, {:cleanup_denied, :cleanup_grant_required}} =
             cleanup_fn.(%{http_method: "DELETE"})

    refute_received {:resolved, _, _, _}
  end

  test "changed method or malformed token cannot reach the transport" do
    for result <- [
          {:ok, %{auth_method: "none"}},
          {:ok, %{auth_method: "oauth", token: "bad\r\nheader"}}
        ] do
      {:ok, state} = RuntimeAuthProvider.init(config(result))
      assert catch_exit(RuntimeAuthProvider.get_token(state)) == :mcp_credentials_unavailable
    end
  end

  test "static request headers are resolved only when a request is submitted" do
    config = %{
      config({:ok, %{auth_method: "basic", headers: [{"authorization", "Basic dXNlcjpwYXNz"}]}})
      | auth_method: "basic"
    }

    {:ok, state} = RuntimeAuthProvider.init(config)

    assert {:ok, [{"authorization", "Basic dXNlcjpwYXNz"}], ^state} =
             RuntimeAuthProvider.get_headers(state)

    assert_receive {:resolved, "tenant", "connection", 1}
  end

  test "the complete header provider rejects endpoint or header binding mismatches" do
    for result <- [
          %{
            auth_method: "oauth",
            token: "synthetic-house-valid",
            endpoint: "https://different.example.test/mcp"
          },
          %{
            auth_method: "oauth",
            token: "synthetic-house-valid",
            headers: [{"authorization", "Bearer stale"}]
          },
          %{
            auth_method: "oauth",
            token: "synthetic-house-valid",
            headers: [{"host", "other.example.test"}]
          }
        ] do
      {:ok, state} = RuntimeAuthProvider.init(config({:ok, result}))
      assert catch_exit(RuntimeAuthProvider.get_headers(state)) == :mcp_credentials_unavailable
    end
  end

  test "static method labels cannot substitute unrelated headers for their required authorization" do
    for method <- ["bearer", "basic"] do
      configuration = %{
        config({:ok, %{auth_method: method, headers: [{"x-workspace", "value"}]}})
        | auth_method: method
      }

      {:ok, state} = RuntimeAuthProvider.init(configuration)
      assert catch_exit(RuntimeAuthProvider.get_headers(state)) == :mcp_credentials_unavailable
    end
  end

  @tag :integration
  test "House tool calls use renewed bearer and cleanup token at the wire" do
    owner = self()
    server = start_supervised!({Vxpipe.MCP.CheckHTTPFixture, owner: owner})
    host = SessionHost.start!()

    credentials =
      start_supervised!(
        {Agent,
         fn ->
           {:ok,
            %{
              auth_method: "bearer",
              headers: [{"authorization", "Bearer synthetic-house-initial"}]
            }}
         end}
      )

    {:ok, auth} =
      RuntimeAuthProvider.init(%{
        tenant: "tenant",
        connection_id: "connection",
        generation: 1,
        auth_method: "bearer",
        endpoint: "https://mcp.example.test/mcp",
        resolver: {RuntimeAuthFixture, {owner, fn -> Agent.get(credentials, & &1) end}}
      })

    {:ok, key} =
      ConnectionKey.new(
        scope: :tenant,
        tenant_id: "tenant",
        integration_id: "house-renewed-#{System.unique_integer([:positive])}",
        credential_generation: "1"
      )

    assert {:ok, connection} =
             Connections.open_loopback_test(
               key,
               [
                 endpoint: Vxpipe.MCP.CheckHTTPFixture.endpoint(server),
                 runtime_authentication: auth
               ],
               owner: host,
               runtime: HouseRuntime,
               protocol: HouseClient
             )

    client = Connection.client(connection)
    assert_receive {:check_http, "initialize", init_headers}
    assert {"authorization", "Bearer synthetic-house-initial"} in init_headers

    Agent.update(credentials, fn _ ->
      {:ok,
       %{auth_method: "bearer", headers: [{"authorization", "Bearer synthetic-house-renewed"}]}}
    end)

    assert {:ok, _} = HouseClient.list_tools(client, nil, 5_000)
    assert_receive {:check_http, "tools/list", renewed_headers}
    assert {"authorization", "Bearer synthetic-house-renewed"} in renewed_headers

    Agent.update(credentials, fn _ ->
      {:ok,
       %{auth_method: "bearer", headers: [{"authorization", "Bearer synthetic-house-cleanup"}]}}
    end)

    assert :ok = Connections.close(connection)
    assert_receive {:check_http, "DELETE", delete_headers}
    assert {"authorization", "Bearer synthetic-house-cleanup"} in delete_headers
  end

  @tag :integration
  test "House standalone stream resumes with cursor and renewed headers" do
    owner = self()
    server = start_supervised!({Vxpipe.MCP.CumulativeSSEServer, owner: owner})

    tokens =
      start_supervised!(
        {Agent, fn -> {:ok, %{auth_method: "oauth", token: "synthetic-house-initial"}} end}
      )

    {:ok, auth} =
      RuntimeAuthProvider.init(%{
        tenant: "tenant",
        connection_id: "connection",
        generation: 1,
        auth_method: "oauth",
        endpoint: "https://mcp.example.test/mcp",
        resolver: {RuntimeAuthFixture, {owner, fn -> Agent.get(tokens, & &1) end}}
      })

    {_normalized, connect} =
      house_connect(auth, Vxpipe.MCP.CumulativeSSEServer.endpoint(server),
        allowed_private_hosts: ["127.0.0.1"]
      )

    endpoint = Vxpipe.MCP.CumulativeSSEServer.endpoint(server)

    assert {:ok, client} =
             McpHouse.Client.connect(endpoint, connect ++ [protocol_version: "2025-11-25"])

    assert_receive {:resolved, "tenant", "connection", 1}, 2_000
    assert_receive {:cumulative_sse_request, "initialize", _}, 2_000
    assert_receive {:cumulative_sse_request, "notifications/initialized", _}, 2_000
    assert {:ok, stream_op} = McpHouse.Client.open_session_stream(client)

    assert_receive {:cumulative_sse_authorization, "GET", ["Bearer synthetic-house-initial"]},
                   2_000

    assert_receive {:cumulative_sse_initial_stream, initial}, 2_000

    Agent.update(tokens, fn _ ->
      {:ok, %{auth_method: "oauth", token: "synthetic-house-renewed"}}
    end)

    send(initial, :close_stream)
    assert_receive {:cumulative_sse_resumed_stream, resumed, ["event-1"]}, 2_000

    assert_receive {:cumulative_sse_authorization, "GET", ["Bearer synthetic-house-renewed"]},
                   2_000

    Agent.update(tokens, fn _ ->
      {:ok, %{auth_method: "oauth", token: "synthetic-house-cleanup"}}
    end)

    _ = McpHouse.Client.cancel(stream_op)
    assert :ok = McpHouse.Client.close(client)

    assert_receive {:cumulative_sse_authorization, "DELETE", ["Bearer synthetic-house-cleanup"]},
                   2_000

    send(resumed, :close_stream)
  end

  @tag :integration
  test "House credential denial on resume unblocks without duplicate submission" do
    owner = self()
    server = start_supervised!({Vxpipe.MCP.CumulativeSSEServer, owner: owner})

    tokens =
      start_supervised!(
        {Agent, fn -> {:ok, %{auth_method: "oauth", token: "synthetic-house-initial"}} end}
      )

    {:ok, auth} =
      RuntimeAuthProvider.init(%{
        tenant: "tenant",
        connection_id: "connection",
        generation: 1,
        auth_method: "oauth",
        endpoint: "https://mcp.example.test/mcp",
        resolver: {RuntimeAuthFixture, {owner, fn -> Agent.get(tokens, & &1) end}}
      })

    {_normalized, connect} =
      house_connect(auth, Vxpipe.MCP.CumulativeSSEServer.endpoint(server),
        allowed_private_hosts: ["127.0.0.1"]
      )

    endpoint = Vxpipe.MCP.CumulativeSSEServer.endpoint(server)

    assert {:ok, client} =
             McpHouse.Client.connect(endpoint, connect ++ [protocol_version: "2025-11-25"])

    assert_receive {:resolved, "tenant", "connection", 1}, 2_000
    assert_receive {:cumulative_sse_request, "initialize", _}, 2_000
    assert_receive {:cumulative_sse_request, "notifications/initialized", _}, 2_000
    assert {:ok, stream_op} = McpHouse.Client.open_session_stream(client)

    assert_receive {:cumulative_sse_authorization, "GET", ["Bearer synthetic-house-initial"]},
                   2_000

    assert_receive {:cumulative_sse_initial_stream, initial}, 2_000

    Agent.update(tokens, fn _ -> {:error, :revoked} end)
    send(initial, :close_stream)
    assert {:error, _} = McpHouse.Client.await(stream_op, 2_000)
    refute_received {:cumulative_sse_resumed_stream, _, _}
    refute_received {:cumulative_sse_request, "initialize", _}
    _ = McpHouse.Client.cancel(stream_op)
    assert {:error, _} = McpHouse.Client.close(client)
    refute_received {:cumulative_sse_authorization, "DELETE", _}
  end
end
