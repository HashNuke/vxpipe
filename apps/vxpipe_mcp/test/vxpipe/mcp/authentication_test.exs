defmodule Vxpipe.MCP.AuthenticationTest do
  use ExUnit.Case, async: true

  alias Vxpipe.MCP.Authentication

  test "builds only the closed none, bearer, and custom-header variants" do
    assert {:ok, []} = Authentication.headers(:none)
    assert {:ok, []} = Authentication.headers(nil)

    assert {:ok, [{"authorization", "Bearer private-token"}]} =
             Authentication.headers(type: :bearer, token: "private-token")

    assert {:ok, [{"x-api-key", "private-key"}, {"x-tenant", "tenant-one"}]} =
             Authentication.headers(
               type: :custom_headers,
               headers: [{"X-API-Key", "private-key"}, {"x-tenant", "tenant-one"}]
             )
  end

  test "reserves routing, hop-by-hop and framing fields while preserving extension headers" do
    for name <-
          ~w(Content-Encoding Expect Keep-Alive Proxy-Authenticate Proxy-Authorization Proxy-Connection TE Trailer Upgrade MCP-Method MCP-Name McP-Param-Tool) do
      assert {:error, :invalid_authentication} =
               Authentication.headers(type: :custom_headers, headers: [{name, "fixture"}])
    end

    assert {:ok, [{"mcp-example", "a\tb"}]} =
             Authentication.headers(type: :custom_headers, headers: [{"MCP-Example", "a\tb"}])
  end

  test "rejects malformed credentials and transport-owned custom headers" do
    for authentication <- [
          [type: :bearer, token: ""],
          [type: :bearer, token: "part=part"],
          [type: :bearer, token: "value\r\ninjected"],
          [type: :custom_headers, headers: [{"bad header", "value"}]],
          [type: :custom_headers, headers: [{"x-valid", "value\nnext"}]],
          [type: :custom_headers, headers: [{"host", "other.example"}]],
          [type: :custom_headers, headers: [{"Content-Length", "12"}]],
          [type: :custom_headers, headers: [{"MCP-Session-Id", "session"}]],
          [
            type: :custom_headers,
            headers: [{"X-API-Key", "one"}, {"x-api-key", "two"}]
          ],
          [type: :other]
        ] do
      assert {:error, :invalid_authentication} = Authentication.headers(authentication)
    end
  end

  test "stored inventory matches runtime Unicode lowercasing and reports only safe ASCII names" do
    # Kelvin sign U+212A lowercases to "k" with historical Unicode semantics,
    # while :ascii mode would leave it unchanged.
    assert {:ok, [{"x-key", "ok"}]} =
             Authentication.headers(type: :custom_headers, headers: [{"X-\u212AEY", "ok"}])

    assert [] =
             Authentication.stored_header_issues([%{"name" => "X-\u212AEY", "value" => "ok"}])

    assert [%{name: "te", reason: :reserved}] =
             Authentication.stored_header_issues([%{"name" => "TE", "value" => "fixture"}])

    invalid =
      Authentication.stored_header_issues([
        %{"name" => "bad header", "value" => "secret-value"},
        %{"name" => "X-Valid", "value" => " secret-edge"},
        %{"name" => "X-Other", "value" => "bad\nvalue"}
      ])

    assert [
             %{reason: :invalid_name},
             %{name: "x-valid", reason: :edge_whitespace},
             %{name: "x-other", reason: :invalid_value}
           ] = invalid

    # Invalid names are never echoed and values never leak into findings.
    refute JSON.encode!(invalid) =~ "secret-value"
    refute JSON.encode!(invalid) =~ "bad header"

    for finding <-
          invalid ++ Authentication.stored_header_issues([%{"name" => "TE", "value" => "x"}]) do
      case finding do
        %{name: name} -> assert name =~ ~r/\A[!#$%&'*+\-.^_`|~0-9a-z]+\z/
        %{reason: :invalid_name} -> :ok
        %{reason: reason} when reason in [:invalid_headers, :invalid_entry, :unreadable] -> :ok
      end
    end
  end
end
