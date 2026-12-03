defmodule Vxpipe.MCP.HouseCredentialWireBudgetTest do
  @moduledoc false
  # Focused QA for credential wire budgets through the real supervised
  # check/connection defaults. Asserts privately: failures report digests and
  # byte sizes, never secret values.
  use ExUnit.Case, async: false

  alias Vxpipe.MCP.{
    CheckHTTPFixture,
    ConnectionCheck,
    Connection,
    ConnectionKey,
    Connections,
    HouseClient,
    RuntimeAuthProvider,
    StaticConfiguration,
    WireBudgetFixture
  }

  alias Vxpipe.MCP.Test.{RuntimeAuthFixture, SessionHost}

  @wire_timeout 2_000

  test "a saved OAuth session sends the largest admitted token and retires with its current grant" do
    server = start_supervised!({WireBudgetFixture, owner: self()})
    endpoint = WireBudgetFixture.endpoint(server)
    token = String.duplicate("t", 8_185)
    current = String.duplicate("c", 8_185)

    grants = %{
      request: {:ok, %{auth_method: "oauth", endpoint: endpoint, token: token}},
      cleanup: {:ok, %{auth_method: "oauth", endpoint: endpoint, token: current}}
    }

    config = %{
      oauth_config(token)
      | endpoint: endpoint,
        resolver: {RuntimeAuthFixture, {self(), grants}}
    }

    assert {:ok, auth} = RuntimeAuthProvider.init(config)

    assert {:ok, connection} =
             Connections.open_loopback_test(
               connection_key("wire-budget-oauth"),
               [endpoint: endpoint, runtime_authentication: auth],
               owner: SessionHost.start!()
             )

    assert_receive {:wire_budget_http, "initialize", initialized}, @wire_timeout
    assert_private_authorization(initialized, "Bearer " <> token)
    assert {:ok, _} = HouseClient.list_tools(Connection.client(connection), nil, @wire_timeout)
    assert_receive {:wire_budget_http, "tools/list", listed}, @wire_timeout
    assert_private_authorization(listed, "Bearer " <> token)
    assert :ok = Connections.close(connection)
    assert_receive {:wire_budget_http, "DELETE", retired}, @wire_timeout
    assert_private_authorization(retired, "Bearer " <> current)
  end

  test "Basic credential reaches the check wire through default check budgets" do
    server = start_supervised!({CheckHTTPFixture, owner: self()})
    username = "wire-user"
    password = "wire-pass-" <> String.duplicate("p", 32)

    config = static_config!("basic", %{"username" => username, "password" => password})
    config = %{config | endpoint: CheckHTTPFixture.endpoint(server)}

    assert {:ok, %{catalog: []}} = ConnectionCheck.run_loopback_test("tenant", config)

    assert_receive {:check_http, "initialize", init_headers}, @wire_timeout

    assert_private_authorization(
      init_headers,
      "Basic " <> Base.encode64(username <> ":" <> password)
    )

    assert_receive {:check_http, "DELETE", delete_headers}, @wire_timeout

    assert_private_authorization(
      delete_headers,
      "Basic " <> Base.encode64(username <> ":" <> password)
    )
  end

  test "8192-byte bearer reaches the check wire; 8193 is rejected at admission" do
    admitted = String.duplicate("a", 8_192)
    oversized = String.duplicate("a", 8_193)

    assert {:ok, _} = Vxpipe.MCP.Authentication.headers(type: :bearer, token: admitted)

    assert {:error, :invalid_authentication} =
             Vxpipe.MCP.Authentication.headers(type: :bearer, token: oversized)

    case StaticConfiguration.new(%{
           "endpoint" => "https://mcp.example.test/mcp",
           "auth_method" => "bearer",
           "credentials" => %{"token" => oversized}
         }) do
      {:error, :invalid_mcp_authentication} -> :ok
      _ -> flunk("oversized bearer was not rejected at static admission")
    end

    server = start_supervised!({CheckHTTPFixture, owner: self()})
    config = static_config!("bearer", %{"token" => admitted})
    config = %{config | endpoint: CheckHTTPFixture.endpoint(server)}

    assert {:ok, %{catalog: []}} = ConnectionCheck.run_loopback_test("tenant", config)

    assert_receive {:check_http, "initialize", init_headers}, @wire_timeout
    assert_private_authorization(init_headers, "Bearer " <> admitted)

    assert_receive {:check_http, "DELETE", delete_headers}, @wire_timeout
    assert_private_authorization(delete_headers, "Bearer " <> admitted)
  end

  test "8192-byte bearer reaches the connection wire through default connection budgets" do
    admitted = String.duplicate("b", 8_192)
    server = start_supervised!({WireBudgetFixture, owner: self()})
    host = SessionHost.start!()

    assert {:ok, connection} =
             Connections.open_loopback_test(
               connection_key("wire-budget-bearer"),
               [
                 endpoint: WireBudgetFixture.endpoint(server),
                 authentication: [type: :bearer, token: admitted]
               ],
               owner: host
             )

    assert_receive {:wire_budget_http, "initialize", init_headers}, @wire_timeout
    assert_private_authorization(init_headers, "Bearer " <> admitted)

    assert :ok = Connections.close(connection)
    assert_receive {:wire_budget_http, "DELETE", delete_headers}, @wire_timeout
    assert_private_authorization(delete_headers, "Bearer " <> admitted)
    refute_received {:wire_budget_unexpected, _}
  end

  test "OAuth token admission is bounded while durable storage accepts 32768 bytes" do
    # Static bearer admission allows an 8192-byte token...
    assert {:ok, _} =
             Vxpipe.MCP.Authentication.headers(type: :bearer, token: String.duplicate("t", 8_192))

    assert {:error, :invalid_authentication} =
             Vxpipe.MCP.Authentication.headers(
               type: :bearer,
               token: String.duplicate("t", 32_768)
             )

    # ...but the runtime provider re-validates the full "Bearer <token>" header
    # value against the 8192-byte custom value limit, so the largest admitted
    # OAuth token here is 8185 bytes. A storage-sized 32768-byte token is rejected.
    admitted = String.duplicate("t", 8_185)
    just_over = String.duplicate("t", 8_186)
    stored_only = String.duplicate("t", 32_768)

    assert {:ok, admitted_state} = RuntimeAuthProvider.init(oauth_config(admitted))
    assert {:ok, _headers, _state} = RuntimeAuthProvider.get_headers(admitted_state)

    assert {:ok, over_state} = RuntimeAuthProvider.init(oauth_config(just_over))
    assert catch_exit(RuntimeAuthProvider.get_headers(over_state)) == :mcp_credentials_unavailable

    assert {:ok, oversized_state} = RuntimeAuthProvider.init(oauth_config(stored_only))

    assert catch_exit(RuntimeAuthProvider.get_headers(oversized_state)) ==
             :mcp_credentials_unavailable
  end

  test "32 maximum 8192-byte custom values reach the check wire within the combined budget" do
    values =
      for index <- 1..32,
          do:
            {String.pad_trailing("x-wire-budget-#{pad(index)}", 128, "x"),
             String.duplicate("v", 8_192)}

    assert {:ok, normalized} =
             Vxpipe.MCP.Authentication.headers(type: :custom_headers, headers: values)

    assert length(normalized) == 32

    combined =
      Enum.reduce(normalized, 0, fn {name, value}, total ->
        total + byte_size(name) + byte_size(value) + 4
      end)

    assert combined == 266_368

    server = start_supervised!({CheckHTTPFixture, owner: self()})

    config =
      static_config!("headers", %{
        "headers" => Enum.map(values, fn {name, value} -> %{"name" => name, "value" => value} end)
      })

    config = %{config | endpoint: CheckHTTPFixture.endpoint(server)}

    assert {:ok, %{catalog: []}} = ConnectionCheck.run_loopback_test("tenant", config)

    assert_receive {:check_http, "initialize", init_headers}, @wire_timeout
    assert_private_custom_headers(init_headers, normalized)

    assert_receive {:check_http, "DELETE", _}, @wire_timeout

    oversized = values ++ [{"x-wire-budget-extra", "value"}]

    assert {:error, :invalid_authentication} =
             Vxpipe.MCP.Authentication.headers(type: :custom_headers, headers: oversized)
  end

  test "legitimate mcp-example and internal HTAB reach the check wire" do
    legitimate = [{"mcp-example", "a\tb"}, {"x-internal-htab", "left\tright"}]

    assert {:ok, _} =
             Vxpipe.MCP.Authentication.headers(type: :custom_headers, headers: legitimate)

    server = start_supervised!({CheckHTTPFixture, owner: self()})

    config =
      static_config!("headers", %{
        "headers" =>
          Enum.map(legitimate, fn {name, value} -> %{"name" => name, "value" => value} end)
      })

    config = %{config | endpoint: CheckHTTPFixture.endpoint(server)}

    assert {:ok, %{catalog: []}} = ConnectionCheck.run_loopback_test("tenant", config)

    assert_receive {:check_http, "initialize", init_headers}, @wire_timeout
    assert_private_custom_headers(init_headers, legitimate)
    assert_receive {:check_http, "DELETE", _}, @wire_timeout
  end

  defp static_config!(method, credentials) do
    case StaticConfiguration.new(%{
           "endpoint" => "https://mcp.example.test/mcp",
           "auth_method" => method,
           "credentials" => credentials
         }) do
      {:ok, config} -> config
      _ -> flunk("static configuration was rejected")
    end
  end

  defp oauth_config(token) do
    %{
      tenant: "tenant",
      connection_id: "wire-budget-oauth",
      generation: 1,
      auth_method: "oauth",
      endpoint: "https://mcp.example.test/mcp",
      resolver: {RuntimeAuthFixture, {self(), {:ok, %{auth_method: "oauth", token: token}}}}
    }
  end

  defp connection_key(suffix) do
    {:ok, key} =
      ConnectionKey.new(
        scope: :tenant,
        tenant_id: "wire-budget",
        integration_id: "#{suffix}-#{System.unique_integer([:positive])}",
        credential_generation: "1"
      )

    key
  end

  defp assert_private_authorization(headers, expected)
       when is_list(headers) and is_binary(expected) do
    matches = for {name, value} <- headers, String.downcase(name) == "authorization", do: value

    if matches == [] do
      flunk("missing authorization at wire")
    else
      actual = hd(matches)

      unless byte_size(actual) == byte_size(expected) do
        flunk("authorization byte size mismatch")
      end

      unless :crypto.hash(:sha256, actual) == :crypto.hash(:sha256, expected) do
        flunk("authorization digest mismatch")
      end

      :ok
    end
  end

  defp assert_private_custom_headers(wire_headers, expected_headers) do
    downcased = for {name, value} <- wire_headers, do: {String.downcase(name), value}

    Enum.each(expected_headers, fn {name, expected_value} ->
      wanted = String.downcase(name)

      case List.keyfind(downcased, wanted, 0) do
        {^wanted, actual} ->
          unless byte_size(actual) == byte_size(expected_value) do
            flunk("custom header size mismatch for budget field")
          end

          unless :crypto.hash(:sha256, actual) == :crypto.hash(:sha256, expected_value) do
            flunk("custom header digest mismatch for budget field")
          end

        nil ->
          flunk("missing custom header at wire")
      end
    end)

    :ok
  end

  defp pad(index), do: String.pad_leading(Integer.to_string(index), 2, "0")
end
