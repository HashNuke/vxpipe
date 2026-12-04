defmodule Vxpipe.MCP.ClientOptionsTest do
  use ExUnit.Case, async: true

  alias Vxpipe.MCP.ClientOptions

  test "carries only the guarded runtime provider through the fixed transport profile" do
    {:ok, state} =
      Vxpipe.MCP.RuntimeAuthProvider.init(%{
        tenant: "tenant",
        connection_id: "connection",
        generation: 1,
        auth_method: "oauth",
        endpoint: "https://mcp.example.test/mcp",
        resolver: {Vxpipe.MCP.Test.RuntimeAuthFixture, {self(), {:error, :revoked}}}
      })

    assert {:ok, options} =
             ClientOptions.build(
               endpoint: "https://mcp.example.test/mcp",
               runtime_authentication: state
             )

    assert options[:auth_provider] == {Vxpipe.MCP.OAuthSessionHeaders, state}
    assert {:ok, ^state} = Vxpipe.MCP.RuntimeAuthProvider.init(state)
    refute_received {:resolved, _, _, _}

    assert {:error, :invalid_authentication} =
             ClientOptions.build(
               endpoint: "https://other.example.test/mcp",
               runtime_authentication: state
             )

    assert {:error, :invalid_authentication} =
             ClientOptions.build(
               endpoint: "https://mcp.example.test/mcp",
               runtime_authentication: %{resolver: :unchecked}
             )
  end

  test "pins the supported protocol and safe transport defaults" do
    assert {:ok, options} =
             ClientOptions.build(
               endpoint: "https://mcp.example.test/rpc",
               authentication: [type: :bearer, token: "private"]
             )

    assert options[:url] == "https://mcp.example.test/rpc"
    assert options[:reconnect] == true
    assert options[:headers] == [{"authorization", "Bearer private"}]

    refute Enum.any?(
             [:transport, :security, :protocol_mode, :retry_policy],
             &Keyword.has_key?(options, &1)
           )

    assert {:ok, %{connect: connect}} = Vxpipe.MCP.HouseOptions.build(options)
    assert connect[:protocol_version] == "2025-11-25"
    assert connect[:network_policy][:allow_address].("mcp.example.test", {8, 8, 8, 8})
    refute connect[:network_policy][:allow_address].("mcp.example.test", {127, 0, 0, 1})

    assert options[:max_request_bytes] == 262_144
    assert options[:max_response_bytes] == 262_144
    assert options[:max_stream_buffer_bytes] == 262_144
    assert options[:dns_timeout_ms] == 1_000
    assert options[:timeout] == 5_000
    assert options[:request_timeout] == 30_000
  end

  test "rejects raw transport headers and invalid authentication before startup" do
    assert {:error, :invalid_authentication} =
             ClientOptions.build(
               endpoint: "https://mcp.example.test/rpc",
               headers: [{"authorization", "Bearer private"}]
             )

    assert {:error, :invalid_authentication} =
             ClientOptions.build(
               endpoint: "https://mcp.example.test/rpc",
               authentication: [type: :custom_headers, headers: [{"accept", "text/plain"}]]
             )
  end

  test "rejects plaintext remote endpoints" do
    assert {:error, :https_required} =
             ClientOptions.build(endpoint: "http://mcp.example.test/rpc")

    assert {:error, :https_required} =
             ClientOptions.build(
               endpoint: "http://127.0.0.1:4321/rpc",
               test_mode: true
             )
  end

  test "accepts validated transport and network limits" do
    assert {:ok, options} =
             ClientOptions.build(
               endpoint: "https://internal.example.test/rpc",
               limits: [
                 max_request_bytes: 4_096,
                 max_response_bytes: 8_192,
                 max_stream_buffer_bytes: 2_048,
                 dns_timeout_ms: 250,
                 connect_timeout_ms: 750,
                 request_timeout_ms: 4_000
               ],
               allowed_private_hosts: ["internal.example.test"]
             )

    assert options[:max_request_bytes] == 4_096
    assert options[:max_response_bytes] == 8_192
    assert options[:max_stream_buffer_bytes] == 2_048
    assert options[:dns_timeout_ms] == 250
    assert options[:timeout] == 750
    assert options[:request_timeout] == 4_000
    assert options[:allowed_private_hosts] == ["internal.example.test"]

    assert {:error, {:invalid_limit, :max_response_bytes}} =
             ClientOptions.build(
               endpoint: "https://mcp.example.test/rpc",
               limits: [max_response_bytes: 0]
             )
  end

  test "production excludes loopback origins even when an operator private-host list includes them" do
    for host <- [
          "localhost",
          "LOCALHOST",
          "127.0.0.1",
          "127.23.45.67",
          "[::1]",
          "[0:0:0:0:0:0:0:1]"
        ] do
      assert {:error, :invalid_endpoint} =
               ClientOptions.build(
                 endpoint: "https://#{host}/mcp",
                 allowed_private_hosts: [host]
               )
    end
  end

  test "constructs plaintext transport only through the loopback test API" do
    assert {:ok, options} =
             ClientOptions.build_loopback_test(endpoint: "http://127.0.0.1:4321/rpc")

    assert options[:url] == "http://127.0.0.1:4321/rpc"
    assert options[:reconnect] == false

    assert {:ok, post_only_options} =
             ClientOptions.build_loopback_test(
               endpoint: "http://127.0.0.1:4321/rpc",
               use_sse: false
             )

    assert post_only_options[:use_sse] == false

    assert {:error, :invalid_sse_mode} =
             ClientOptions.build_loopback_test(
               endpoint: "http://127.0.0.1:4321/rpc",
               use_sse: :sometimes
             )

    assert {:ok, reconnecting_options} =
             ClientOptions.build_loopback_test(
               endpoint: "http://localhost:4321/rpc",
               reconnect: true
             )

    assert reconnecting_options[:reconnect] == true

    assert {:error, :loopback_required} =
             ClientOptions.build_loopback_test(endpoint: "http://mcp.example.test/rpc")
  end
end
