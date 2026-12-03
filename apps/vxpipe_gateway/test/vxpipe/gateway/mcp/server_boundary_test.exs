defmodule Vxpipe.Gateway.MCP.ServerBoundaryTest do
  use ExUnit.Case, async: true
  import Plug.Conn
  alias Vxpipe.Gateway.MCP.{Admission, Endpoint, SessionStore}
  alias Vxpipe.Gateway.Test.MCPOAuth

  setup do
    store = start_supervised!({SessionStore, name: nil})
    admission = start_supervised!({Admission, name: nil})

    executions = :atomics.new(1, [])

    options =
      Endpoint.init(
        enabled: true,
        issuer: "https://localhost",
        resource: "https://localhost/mcp",
        allowed_hosts: ["localhost"],
        admission: admission,
        session_store: store,
        call_options: [admin_repository: {__MODULE__, executions}],
        authentication: {__MODULE__, nil}
      )

    %{options: options, executions: executions}
  end

  def authenticate(nil, "fixture"), do: {:ok, MCPOAuth.actor()}

  def search_tenants(counter, _scope, _query, 25, 0) do
    :atomics.add(counter, 1, 1)
    {:ok, {[], 0}}
  end

  for version <- ~w(2024-11-05 2025-03-26 2025-06-18 2025-11-25) do
    @version version
    test "POST sessions negotiated for #{@version} enforce request IDs and single-message framing",
         %{options: options} do
      initialized =
        post(options, %{
          jsonrpc: "2.0",
          id: 1,
          method: "initialize",
          params: %{
            protocolVersion: @version,
            capabilities: %{},
            clientInfo: %{name: "probe", version: "1"}
          }
        })

      assert %{"result" => %{"protocolVersion" => @version, "capabilities" => %{"tools" => %{}}}} =
               JSON.decode!(initialized.resp_body)

      assert [session] = get_resp_header(initialized, "mcp-session-id")

      notification =
        post(options, %{jsonrpc: "2.0", method: "notifications/initialized"}, session, @version)

      assert {notification.status, notification.resp_body} == {202, ""}
      ping = %{jsonrpc: "2.0", id: 2, method: "ping"}
      first = post(options, ping, session, @version)
      assert %{"result" => %{}, "id" => 2} = JSON.decode!(first.resp_body)
      assert get_resp_header(first, "mcp-protocol-version") == [@version]
      duplicate = post(options, ping, session, @version)
      assert duplicate.status == 400

      assert %{"error" => %{"data" => %{"type" => "duplicate_request_id"}}} =
               JSON.decode!(duplicate.resp_body)

      call = %{
        jsonrpc: "2.0",
        id: 5,
        method: "tools/call",
        params: %{name: "list_tenants", arguments: %{}}
      }

      result = post(options, call, session, @version) |> Map.fetch!(:resp_body) |> JSON.decode!()

      assert %{
               "structuredContent" => %{"items" => []} = page,
               "content" => [%{"type" => "text", "text" => text}]
             } = result["result"]

      assert JSON.decode!(text) == page

      invalid_cursor = %{
        jsonrpc: "2.0",
        id: 6,
        method: "tools/list",
        params: %{cursor: "invalid"}
      }

      rejected = post(options, invalid_cursor, session, @version)
      assert rejected.status == 200
      assert %{"error" => %{"code" => -32602}} = JSON.decode!(rejected.resp_body)
      assert post(options, invalid_cursor, nil, @version).status == 400
      assert post(options, [%{ping | id: 3}], session, @version).status == 400
    end
  end

  test "established sessions recover negotiated revision when version header is omitted", %{
    options: options
  } do
    version = "2025-03-26"

    initialized =
      post(options, %{
        jsonrpc: "2.0",
        id: 1,
        method: "initialize",
        params: %{
          protocolVersion: version,
          capabilities: %{},
          clientInfo: %{name: "probe", version: "1"}
        }
      })

    assert [session] = get_resp_header(initialized, "mcp-session-id")
    assert get_resp_header(initialized, "mcp-protocol-version") == [version]

    ping = %{jsonrpc: "2.0", id: 2, method: "ping"}
    recovered = post_with_headers(options, ping, [{"mcp-session-id", session}])

    assert recovered.status == 200
    assert %{"result" => %{}, "id" => 2} = JSON.decode!(recovered.resp_body)
    assert get_resp_header(recovered, "mcp-protocol-version") == [version]
    assert get_resp_header(recovered, "mcp-session-id") == [session]
  end

  test "x-session-id alias matches mcp-session-id priority", %{options: options} do
    version = "2025-11-25"

    initialized =
      post(options, %{
        jsonrpc: "2.0",
        id: 1,
        method: "initialize",
        params: %{
          protocolVersion: version,
          capabilities: %{},
          clientInfo: %{name: "probe", version: "1"}
        }
      })

    assert [session] = get_resp_header(initialized, "mcp-session-id")

    ping = %{jsonrpc: "2.0", id: 2, method: "ping"}

    via_legacy =
      post_with_headers(options, ping, [
        {"mcp-protocol-version", version},
        {"x-session-id", session}
      ])

    assert via_legacy.status == 200
    assert get_resp_header(via_legacy, "mcp-session-id") == [session]

    both_same =
      post_with_headers(options, %{ping | id: 3}, [
        {"mcp-protocol-version", version},
        {"mcp-session-id", session},
        {"x-session-id", session}
      ])

    assert both_same.status == 200

    conflict =
      post_with_headers(options, %{ping | id: 4}, [
        {"mcp-protocol-version", version},
        {"mcp-session-id", session},
        {"x-session-id", session <> "other"}
      ])

    assert conflict.status == 400
    assert get_resp_header(conflict, "mcp-session-id") == []
    assert get_resp_header(conflict, "mcp-protocol-version") != []
    assert %{"id" => nil} = JSON.decode!(conflict.resp_body)
  end

  test "session id grammar rejects spaces and overlong values without echo", %{options: options} do
    version = "2025-11-25"

    initialized =
      post(options, %{
        jsonrpc: "2.0",
        id: 1,
        method: "initialize",
        params: %{
          protocolVersion: version,
          capabilities: %{},
          clientInfo: %{name: "probe", version: "1"}
        }
      })

    assert [session] = get_resp_header(initialized, "mcp-session-id")
    ping = %{jsonrpc: "2.0", id: 2, method: "ping"}

    spaced =
      post_with_headers(options, ping, [
        {"mcp-protocol-version", version},
        {"mcp-session-id", session <> " with space"}
      ])

    assert spaced.status == 400
    assert get_resp_header(spaced, "mcp-session-id") == []
    assert get_resp_header(spaced, "mcp-protocol-version") != []
    assert %{"id" => nil} = JSON.decode!(spaced.resp_body)
    refute spaced.resp_body =~ "with space"

    overlong =
      post_with_headers(options, ping, [
        {"mcp-protocol-version", version},
        {"mcp-session-id", String.duplicate("a", 129)}
      ])

    assert overlong.status == 400
    assert get_resp_header(overlong, "mcp-session-id") == []
    assert %{"id" => nil} = JSON.decode!(overlong.resp_body)
  end

  test "duplicate and saturated requests preserve version and session headers", %{
    options: options
  } do
    version = "2025-11-25"

    initialized =
      post(options, %{
        jsonrpc: "2.0",
        id: 1,
        method: "initialize",
        params: %{
          protocolVersion: version,
          capabilities: %{},
          clientInfo: %{name: "probe", version: "1"}
        }
      })

    assert [session] = get_resp_header(initialized, "mcp-session-id")

    ping = %{jsonrpc: "2.0", id: 2, method: "ping"}
    assert post(options, ping, session, version).status == 200

    duplicate = post(options, ping, session, version)
    assert duplicate.status == 400
    assert get_resp_header(duplicate, "mcp-protocol-version") == [version]
    assert get_resp_header(duplicate, "mcp-session-id") == [session]

    assert %{"id" => 2, "error" => %{"data" => %{"type" => "duplicate_request_id"}}} =
             JSON.decode!(duplicate.resp_body)

    # Request-ID saturation uses a bounded store to force 429.
    limited_store =
      start_supervised!({SessionStore, name: nil, max_request_ids: 2},
        id: System.unique_integer([:positive])
      )

    limited_admission =
      start_supervised!({Admission, name: nil}, id: System.unique_integer([:positive]))

    limited_options =
      Endpoint.init(
        enabled: true,
        issuer: "https://localhost",
        resource: "https://localhost/mcp",
        allowed_hosts: ["localhost"],
        admission: limited_admission,
        session_store: limited_store,
        call_options: [admin_repository: {__MODULE__, nil}],
        authentication: {__MODULE__, nil}
      )

    limited_init =
      post(limited_options, %{
        jsonrpc: "2.0",
        id: 1,
        method: "initialize",
        params: %{
          protocolVersion: version,
          capabilities: %{},
          clientInfo: %{name: "probe", version: "1"}
        }
      })

    assert [limited_session] = get_resp_header(limited_init, "mcp-session-id")
    assert post(limited_options, ping, limited_session, version).status == 200

    saturated =
      post(limited_options, %{ping | id: 3}, limited_session, version)

    assert saturated.status == 429
    assert get_resp_header(saturated, "mcp-protocol-version") == [version]
    assert get_resp_header(saturated, "mcp-session-id") == [limited_session]
    assert get_resp_header(saturated, "retry-after") == ["1"]

    assert %{"id" => 3, "error" => %{"data" => %{"type" => "request_id_capacity_exceeded"}}} =
             JSON.decode!(saturated.resp_body)
  end

  test "omitted initialize fields negotiate defaults while invalid ids fail closed", %{
    options: options
  } do
    version = "2025-11-25"

    missing_client =
      post(options, %{
        jsonrpc: "2.0",
        id: 1,
        method: "initialize",
        params: %{protocolVersion: version, capabilities: %{}}
      })

    assert missing_client.status == 200

    assert %{"result" => %{"protocolVersion" => ^version}} =
             JSON.decode!(missing_client.resp_body)

    assert [_session] = get_resp_header(missing_client, "mcp-session-id")

    missing_version =
      post(options, %{
        jsonrpc: "2.0",
        id: 1,
        method: "initialize",
        params: %{capabilities: %{}, clientInfo: %{name: "probe", version: "1"}}
      })

    assert missing_version.status == 200

    assert %{"result" => %{"protocolVersion" => ^version}} =
             JSON.decode!(missing_version.resp_body)

    assert [_session] = get_resp_header(missing_version, "mcp-session-id")

    missing_all =
      post(options, %{jsonrpc: "2.0", id: 1, method: "initialize", params: %{}})

    assert missing_all.status == 200
    assert %{"result" => %{"protocolVersion" => ^version}} = JSON.decode!(missing_all.resp_body)
    assert [_session] = get_resp_header(missing_all, "mcp-session-id")

    invalid_id =
      post(options, %{
        jsonrpc: "2.0",
        id: 1.5,
        method: "initialize",
        params: %{
          protocolVersion: version,
          capabilities: %{},
          clientInfo: %{name: "probe", version: "1"}
        }
      })

    assert invalid_id.status == 400
    assert %{"id" => nil} = JSON.decode!(invalid_id.resp_body)
    assert get_resp_header(invalid_id, "mcp-session-id") == []

    # Only a successful initialize envelope mints.
    valid =
      post(options, %{
        jsonrpc: "2.0",
        id: 1,
        method: "initialize",
        params: %{
          protocolVersion: version,
          capabilities: %{},
          clientInfo: %{name: "probe", version: "1"}
        }
      })

    assert valid.status == 200
    assert %{"result" => %{"protocolVersion" => ^version}} = JSON.decode!(valid.resp_body)
    assert [session] = get_resp_header(valid, "mcp-session-id")
    assert byte_size(session) <= 128
  end

  test "concurrent duplicate tool requests execute the repository callback once", %{
    options: options,
    executions: executions
  } do
    version = "2025-11-25"

    initialized =
      post(options, %{
        jsonrpc: "2.0",
        id: 1,
        method: "initialize",
        params: %{
          protocolVersion: version,
          capabilities: %{},
          clientInfo: %{name: "probe", version: "1"}
        }
      })

    assert [session] = get_resp_header(initialized, "mcp-session-id")

    call = %{
      jsonrpc: "2.0",
      id: 2,
      method: "tools/call",
      params: %{name: "list_tenants", arguments: %{}}
    }

    results =
      1..10
      |> Task.async_stream(
        fn _ -> post(options, call, session, version) end,
        max_concurrency: 8,
        timeout: 5_000
      )
      |> Enum.map(fn {:ok, conn} -> conn end)

    assert :atomics.get(executions, 1) == 1
    assert Enum.count(results, &(&1.status == 200)) == 1
    assert Enum.count(results, &(&1.status == 400)) == 9

    for conn <- results, conn.status == 400 do
      assert get_resp_header(conn, "mcp-protocol-version") == [version]
      assert get_resp_header(conn, "mcp-session-id") == [session]

      assert %{"id" => 2, "error" => %{"data" => %{"type" => "duplicate_request_id"}}} =
               JSON.decode!(conn.resp_body)
    end
  end

  test "june session deletes without a version and reports june", %{options: options} do
    version = "2025-06-18"

    initialized =
      post(options, %{
        jsonrpc: "2.0",
        id: 1,
        method: "initialize",
        params: %{
          protocolVersion: version,
          capabilities: %{},
          clientInfo: %{name: "probe", version: "1"}
        }
      })

    assert [session] = get_resp_header(initialized, "mcp-session-id")

    deleted =
      Plug.Test.conn(:delete, "https://localhost/mcp", "")
      |> put_req_header("authorization", "Bearer fixture")
      |> put_req_header("mcp-session-id", session)
      |> Endpoint.call(options)

    assert deleted.status == 204
    assert get_resp_header(deleted, "mcp-protocol-version") == [version]
    assert deleted.resp_body == ""
  end

  test "delete only honors mcp-session-id", %{options: options} do
    version = "2025-11-25"

    initialized =
      post(options, %{
        jsonrpc: "2.0",
        id: 1,
        method: "initialize",
        params: %{
          protocolVersion: version,
          capabilities: %{},
          clientInfo: %{name: "probe", version: "1"}
        }
      })

    assert [session] = get_resp_header(initialized, "mcp-session-id")

    conflicting =
      Plug.Test.conn(:delete, "https://localhost/mcp", "")
      |> put_req_header("authorization", "Bearer fixture")
      |> put_req_header("mcp-session-id", session)
      |> put_req_header("x-session-id", "other-session")
      |> put_req_header("mcp-protocol-version", version)
      |> Endpoint.call(options)

    assert conflicting.status == 204

    aliased =
      Plug.Test.conn(:delete, "https://localhost/mcp", "")
      |> put_req_header("authorization", "Bearer fixture")
      |> put_req_header("x-session-id", session)
      |> Endpoint.call(options)

    assert aliased.status == 400
  end

  test "replays report latest while mismatches report negotiated with data", %{
    options: options
  } do
    version = "2025-06-18"

    initialized =
      post(options, %{
        jsonrpc: "2.0",
        id: 1,
        method: "initialize",
        params: %{
          protocolVersion: version,
          capabilities: %{},
          clientInfo: %{name: "probe", version: "1"}
        }
      })

    assert [session] = get_resp_header(initialized, "mcp-session-id")

    ping = %{jsonrpc: "2.0", id: 2, method: "ping"}
    assert post(options, ping, session, version).status == 200

    replay = post(options, ping, session, version)
    assert replay.status == 400
    assert get_resp_header(replay, "mcp-protocol-version") == ["2025-11-25"]
    assert get_resp_header(replay, "mcp-session-id") == [session]

    assert %{
             "id" => 2,
             "error" => %{"data" => %{"type" => "duplicate_request_id"}}
           } = JSON.decode!(replay.resp_body)

    mismatch = post(options, %{ping | id: 3}, session, "2025-11-25")
    assert mismatch.status == 400
    assert get_resp_header(mismatch, "mcp-protocol-version") == [version]
    assert get_resp_header(mismatch, "mcp-session-id") == [session]

    assert %{
             "id" => nil,
             "error" => %{"data" => %{"expectedVersion" => ^version}}
           } = JSON.decode!(mismatch.resp_body)

    unsupported = post(options, %{ping | id: 10}, session, "1999-01-01")
    assert unsupported.status == 400
    assert get_resp_header(unsupported, "mcp-protocol-version") == [version]
    assert get_resp_header(unsupported, "mcp-session-id") == [session]

    assert %{
             "id" => nil,
             "error" => %{"data" => %{"expectedVersion" => ^version}}
           } = JSON.decode!(unsupported.resp_body)

    for {id, expected} <- [{session, version}, {"absent", "2025-11-25"}] do
      conn =
        Plug.Test.conn(:post, "https://localhost/mcp", JSON.encode!(ping))
        |> put_req_header("authorization", "Bearer fixture")
        |> put_req_header("content-type", "application/json")
        |> put_req_header("mcp-session-id", id)

      duplicate_headers = [{"mcp-protocol-version", version}, {"mcp-protocol-version", version}]
      reply = Endpoint.call(%{conn | req_headers: duplicate_headers ++ conn.req_headers}, options)
      assert reply.status == 400
      assert get_resp_header(reply, "mcp-session-id") == [id]
      assert get_resp_header(reply, "mcp-protocol-version") == [expected]

      assert %{"id" => nil, "error" => %{"data" => %{"expectedVersion" => ^expected}}} =
               JSON.decode!(reply.resp_body)
    end

    unknown_unsupported = post(options, %{ping | id: 11}, "missing-session-123", "1999-01-01")
    assert unknown_unsupported.status == 400
    assert get_resp_header(unknown_unsupported, "mcp-protocol-version") == ["2025-11-25"]
    assert get_resp_header(unknown_unsupported, "mcp-session-id") == ["missing-session-123"]

    assert %{
             "id" => nil,
             "error" => %{"data" => %{"expectedVersion" => "2025-11-25"}}
           } = JSON.decode!(unknown_unsupported.resp_body)

    delete_unknown =
      Plug.Test.conn(:delete, "https://localhost/mcp")
      |> put_req_header("authorization", "Bearer fixture")
      |> put_req_header("mcp-session-id", "missing-session-123")
      |> put_req_header("mcp-protocol-version", "1999-01-01")
      |> Endpoint.call(options)

    assert delete_unknown.status == 404

    malformed =
      post_with_headers(options, %{ping | id: 4}, [
        {"mcp-protocol-version", version},
        {"mcp-session-id", "bad id!"}
      ])

    assert malformed.status == 400
    assert get_resp_header(malformed, "mcp-protocol-version") == ["2025-11-25"]
    assert get_resp_header(malformed, "mcp-session-id") == []
    assert %{"id" => nil} = JSON.decode!(malformed.resp_body)
  end

  test "initialize with an unknown session id fails closed", %{options: options} do
    version = "2025-06-18"

    params = %{
      protocolVersion: version,
      capabilities: %{},
      clientInfo: %{name: "p", version: "1"}
    }

    body = %{"jsonrpc" => "2.0", "id" => 1, "method" => "initialize", "params" => params}

    missing =
      post_with_headers(options, body, [
        {"mcp-protocol-version", version},
        {"mcp-session-id", "missing-session-123"}
      ])

    assert missing.status == 404
    assert get_resp_header(missing, "mcp-session-id") == []
    assert %{"id" => nil} = JSON.decode!(missing.resp_body)

    aliased =
      post_with_headers(options, body, [
        {"mcp-protocol-version", version},
        {"x-session-id", "missing-session-123"}
      ])

    assert aliased.status == 404
    assert %{"id" => nil} = JSON.decode!(aliased.resp_body)
  end

  test "posts accept vendor, missing and text content types", %{options: options} do
    version = "2025-11-25"

    payload = %{
      "jsonrpc" => "2.0",
      "id" => 1,
      "method" => "initialize",
      "params" => %{
        "protocolVersion" => version,
        "capabilities" => %{},
        "clientInfo" => %{"name" => "probe", "version" => "1"}
      }
    }

    for content_type <- ["application/vnd.api+json", "text/plain", nil] do
      conn = Plug.Test.conn(:post, "https://localhost/mcp", JSON.encode!(payload))
      conn = put_req_header(conn, "authorization", "Bearer fixture")
      conn = if content_type, do: put_req_header(conn, "content-type", content_type), else: conn
      response = Endpoint.call(conn, options)

      assert response.status == 200
      assert %{"result" => %{"protocolVersion" => ^version}} = JSON.decode!(response.resp_body)
    end
  end

  defp post_with_headers(options, body, headers) do
    conn =
      Plug.Test.conn(:post, "https://localhost/mcp", JSON.encode!(body))
      |> put_req_header("authorization", "Bearer fixture")
      |> put_req_header("content-type", "application/json")

    conn =
      Enum.reduce(headers, conn, fn {name, value}, conn -> put_req_header(conn, name, value) end)

    Endpoint.call(conn, options)
  end

  defp post(options, body, session \\ nil, version \\ nil) do
    conn =
      Plug.Test.conn(:post, "https://localhost/mcp", JSON.encode!(body))
      |> put_req_header("authorization", "Bearer fixture")
      |> put_req_header("content-type", "application/json")

    conn = if session, do: put_req_header(conn, "mcp-session-id", session), else: conn
    conn = if version, do: put_req_header(conn, "mcp-protocol-version", version), else: conn
    Endpoint.call(conn, options)
  end
end
