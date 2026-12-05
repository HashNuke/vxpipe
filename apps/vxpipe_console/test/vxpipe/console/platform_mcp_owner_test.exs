defmodule Vxpipe.Console.PlatformMCPOwnerTest do
  use ExUnit.Case, async: false
  import Phoenix.ConnTest
  alias Vxpipe.Console.Test.{FakeUserIdentity, MCPStaticManagementFixture}
  @endpoint Vxpipe.Console.Endpoint

  setup do
    identity = Application.get_env(:vxpipe_console, :user_identity_backend)
    calls = Application.fetch_env!(:vxpipe_calls, Vxpipe.Calls)
    Application.put_env(:vxpipe_console, :user_identity_backend, FakeUserIdentity)

    Application.put_env(
      :vxpipe_calls,
      Vxpipe.Calls,
      Keyword.merge(calls,
        credential_repository: {MCPStaticManagementFixture, self()},
        mcp_connection_repository: {MCPStaticManagementFixture, self()},
        mcp_connection_probe: {MCPStaticManagementFixture, self()},
        mcp_preflight: {MCPStaticManagementFixture, self()}
      )
    )

    on_exit(fn ->
      Application.put_env(:vxpipe_console, :user_identity_backend, identity)
      Application.put_env(:vxpipe_calls, Vxpipe.Calls, calls)
    end)

    :ok
  end

  test "platform connections derive owner from route and never trust body owner" do
    preflight_input = %{"endpoint" => "https://mcp.example.test/mcp", "revision" => "draft-1"}

    conn =
      login()
      |> recycle()
      |> post("https://localhost/api/platform/mcp-discovery", preflight_input)

    assert json_response(conn, 200)["discovery"]["revision"] == "draft-1"
    assert_received {:mcp_preflight, :platform}

    conn = login() |> recycle() |> get("https://localhost/api/platform/mcp-connections")
    assert json_response(conn, 200)["connections"] == []

    input = %{
      "endpoint" => "https://mcp.example.test/mcp",
      "auth_method" => "bearer",
      "credentials" => %{"token" => "synthetic-private"},
      "tenant_key" => "AAAAAAAAAAAAAAAA",
      "owner" => "AAAAAAAAAAAAAAAA"
    }

    conn = login() |> recycle() |> post("https://localhost/api/platform/mcp-connections", input)
    assert json_response(conn, 422)["error"]["code"] == "invalid_mcp_configuration"
    refute_received {:mcp_saved, _, _}

    conn =
      login()
      |> recycle()
      |> post("https://localhost/api/platform/mcp-connections", Map.delete(input, "owner"))

    assert json_response(conn, 201)["connection"]["owner_scope"] == "platform"
    assert_received {:mcp_saved, :platform, %{"token" => "synthetic-private"}}
    refute_received {:mcp_saved, "AAAAAAAAAAAAAAAA", _}
  end

  test "tenant routes still pass binary tenant owner" do
    tenant = "AAAAAAAAAAAAAAAA"

    conn =
      login()
      |> recycle()
      |> post("https://localhost/api/tenants/#{tenant}/mcp-connections", %{
        "endpoint" => "https://mcp.example.test/mcp",
        "auth_method" => "bearer",
        "credentials" => %{"token" => "synthetic-private"}
      })

    assert json_response(conn, 201)["connection"]["id"]
    assert_received {:mcp_saved, ^tenant, _}
  end

  test "platform rejects tenant listing references on preflight, static and OAuth setup" do
    listing = %{
      "directory_id" => "public",
      "integration_id" => "calendar",
      "entry_revision" => 1,
      "page" => %{"scope" => "tenant", "limit" => 20}
    }

    conn =
      login()
      |> recycle()
      |> post("https://localhost/api/platform/mcp-discovery", %{
        "listing" => listing,
        "revision" => "draft-1"
      })

    assert json_response(conn, 422)["error"]["code"] == "invalid_mcp_listing"
    refute_received {:mcp_preflight, :platform}

    conn =
      login()
      |> recycle()
      |> post("https://localhost/api/platform/mcp-connections", %{
        "listing" => listing,
        "credentials" => %{"token" => "synthetic-private"}
      })

    assert json_response(conn, 422)["error"]["code"] in [
             "invalid_mcp_configuration",
             "invalid_mcp_listing"
           ]

    refute_received {:mcp_saved, :platform, _}

    conn =
      login()
      |> recycle()
      |> post("https://localhost/api/platform/mcp-oauth", %{
        "listing" => listing,
        "revision" => "draft-1",
        "credentials" => %{}
      })

    assert json_response(conn, 422)
    refute_received {:mcp_saved, :platform, _}
  end

  test "explicit scope cannot change owner and strict fields are rejected" do
    conn =
      login()
      |> recycle()
      |> post("https://localhost/api/platform/mcp-connections", %{
        "endpoint" => "https://mcp.example.test/mcp",
        "auth_method" => "bearer",
        "credentials" => %{"token" => "synthetic-private"},
        "scope" => "tenant"
      })

    assert json_response(conn, 422)
    refute_received {:mcp_saved, "AAAAAAAAAAAAAAAA", _}
    refute_received {:mcp_saved, :platform, _}

    tenant = "AAAAAAAAAAAAAAAA"

    conn =
      login()
      |> recycle()
      |> post("https://localhost/api/tenants/#{tenant}/mcp-connections", %{
        "endpoint" => "https://mcp.example.test/mcp",
        "auth_method" => "bearer",
        "credentials" => %{"token" => "synthetic-private"},
        "scope" => "platform"
      })

    assert json_response(conn, 422)
    refute_received {:mcp_saved, :platform, _}
  end

  defp login,
    do:
      post(build_conn(), "https://localhost/auth/api/login", %{
        "email" => FakeUserIdentity.email(),
        "password" => FakeUserIdentity.password()
      })
end
