defmodule Vxpipe.Gateway.MCP.FlowToolsTest do
  use ExUnit.Case, async: true

  import Plug.Conn
  import Plug.Test

  alias Vxpipe.Calls

  alias Vxpipe.Calls.{
    Administration,
    FlowSummary,
    InstallationOperator,
    Tenant,
    TestMemoryRepository
  }

  alias Vxpipe.Gateway.Test.MCPOAuth
  alias Vxpipe.Gateway.MCP.{Admission, Endpoint}

  @version "2025-11-25"
  @flow_tools ~w(list_flows get_flow create_flow update_flow publish_flow_revision list_services list_provider_models)

  setup do
    repository = start_supervised!(TestMemoryRepository)

    calls_options = [
      credential_repository: {TestMemoryRepository, repository},
      flow_repository: {TestMemoryRepository, repository},
      admin_repository: {__MODULE__, self()},
      provider_credential_repository: {__MODULE__, self()},
      mcp_connection_repository: {__MODULE__, self()},
      registries: %{host_tools: %{}}
    ]

    {:ok, tenant, _key} = Administration.bootstrap_tenant("MCP flow", [:admin], calls_options)
    actor = MCPOAuth.actor(tenant.key, :flows)
    admission = start_supervised!({Admission, name: nil})

    endpoint = [
      enabled: true,
      issuer: "https://localhost",
      resource: "https://localhost/mcp",
      allowed_hosts: ["localhost"],
      admission: admission,
      authentication: {__MODULE__, actor},
      call_options: calls_options
    ]

    %{endpoint: endpoint, tenant: tenant, actor: actor, calls_options: calls_options}
  end

  test "tenant authors and delegated installation administrators discover and invoke flow tools",
       ctx do
    for actor <- [
          ctx.actor,
          MCPOAuth.actor(ctx.tenant.key, :platform)
        ] do
      endpoint = Keyword.put(ctx.endpoint, :authentication, {__MODULE__, actor})
      session = initialize(endpoint)
      catalog = request(endpoint, session, 2, "tools/list", %{})
      names = Enum.map(JSON.decode!(catalog.resp_body)["result"]["tools"], & &1["name"])
      assert Enum.all?(@flow_tools, &(&1 in names))
      refute "list_providers" in names
    end

    for actor <- [MCPOAuth.actor(ctx.tenant.key, :calls)] do
      endpoint = Keyword.put(ctx.endpoint, :authentication, {__MODULE__, actor})
      session = initialize(endpoint)
      catalog = request(endpoint, session, 2, "tools/list", %{})
      names = Enum.map(JSON.decode!(catalog.resp_body)["result"]["tools"], & &1["name"])
      refute Enum.any?(@flow_tools, &(&1 in names))

      assert invoke(endpoint, session, 3, "list_flows", %{tenant_key: ctx.tenant.key}).status ==
               403
    end

    legacy =
      Keyword.put(
        ctx.endpoint,
        :authentication,
        {__MODULE__, %InstallationOperator{grant: :installation_operator}}
      )

    assert request(legacy, nil, 1, "initialize", %{protocolVersion: @version}).status == 401

    refute_received {:list_specs, _, _, _}
  end

  test "get_flow includes the legacy allocation floor outside the portable source", ctx do
    source = source()
    original = put_in(source, ["participants", "p7"], source["participants"]["assistant"])
    assert {:ok, first} = Calls.Flows.save(ctx.tenant.key, original, ctx.calls_options)

    options =
      Keyword.merge(ctx.calls_options, flow_id: first.flow_id, base_revision: first.revision)

    assert {:ok, _second} = Calls.Flows.save(ctx.tenant.key, source, options)

    read =
      invoke(ctx.endpoint, initialize(ctx.endpoint), 2, "get_flow", %{
        tenant_key: ctx.tenant.key,
        flow_id: first.flow_id
      })
      |> result()

    assert read["structuredContent"]["participant_key_floor"] == 7
    assert read["structuredContent"]["flow_definition"] == source
  end

  test "create, update, historical read and explicit publication use shared immutable revisions",
       ctx do
    session = initialize(ctx.endpoint)

    create =
      invoke(ctx.endpoint, session, 2, "create_flow", %{
        tenant_key: ctx.tenant.key,
        flow_definition: source()
      })
      |> result()

    assert create["isError"] == false

    assert %{
             "flow_id" => id,
             "revision" => 1,
             "validation_errors" => [],
             "validation_warnings" => []
           } = create["structuredContent"]

    assert {:ok, %{published_revision: nil}} =
             Calls.fetch_operator_flow(ctx.actor, ctx.tenant.key, id, ctx.calls_options)

    updated_source = Map.put(source(), "name", "Updated")

    updated =
      invoke(ctx.endpoint, session, 3, "update_flow", %{
        tenant_key: ctx.tenant.key,
        flow_id: id,
        flow_definition: updated_source
      })
      |> result()

    assert updated["structuredContent"]["revision"] == 2

    read =
      invoke(ctx.endpoint, session, 4, "get_flow", %{
        tenant_key: ctx.tenant.key,
        flow_id: id,
        revision: 1
      })
      |> result()

    assert read["structuredContent"] == %{
             "flow_id" => id,
             "revision" => 1,
             "latest_revision" => 2,
             "published_revision" => nil,
             "validation_errors" => [],
             "flow_definition" => source()
           }

    assert [%{"type" => "text", "text" => text}] = read["content"]
    assert JSON.decode!(text) == read["structuredContent"]

    published =
      invoke(ctx.endpoint, session, 5, "publish_flow_revision", %{
        tenant_key: ctx.tenant.key,
        flow_id: id,
        revision: 1
      })
      |> result()

    assert published["structuredContent"] == %{
             "flow_id" => id,
             "published_revision" => 1,
             "validation_warnings" => []
           }

    latest =
      invoke(ctx.endpoint, session, 6, "get_flow", %{
        tenant_key: ctx.tenant.key,
        flow_id: id
      })
      |> result()

    assert latest["structuredContent"]["flow_definition"] == updated_source
    assert latest["structuredContent"]["published_revision"] == 1

    missing =
      invoke(ctx.endpoint, session, 7, "update_flow", %{
        tenant_key: ctx.tenant.key,
        flow_id: "missing",
        flow_definition: source()
      })
      |> result()

    assert missing["isError"] == true
    assert missing["structuredContent"]["error"]["code"] == "flow_not_found"

    assert {:error, :not_found} =
             Calls.fetch_flow(ctx.tenant.key, "missing", 1, ctx.calls_options)
  end

  test "flow and catalog lists paginate without exposing compiled data or credentials", ctx do
    session = initialize(ctx.endpoint)

    listed =
      invoke(ctx.endpoint, session, 2, "list_flows", %{
        tenant_key: ctx.tenant.key,
        page: 2,
        page_size: 2
      })
      |> result()

    assert listed["structuredContent"] == %{
             "items" => [
               %{"flow_id" => "3", "latest_revision" => 2, "published_revision" => 1}
             ],
             "pagination" => %{"page" => 2, "page_size" => 2, "total" => 3, "total_pages" => 2}
           }

    assert_received {:list_specs, _, 2, 2}

    providers =
      invoke(ctx.endpoint, session, 3, "list_services", %{
        tenant_key: ctx.tenant.key,
        capability: "text_to_speech",
        page_size: 1
      })
      |> result()

    assert [%{"service" => "deepgram", "source" => "tenant"}] =
             providers["structuredContent"]["items"]

    assert providers["structuredContent"]["pagination"]["page_size"] == 1

    services =
      invoke(ctx.endpoint, session, 30, "list_services", %{tenant_key: ctx.tenant.key})
      |> result()

    assert services["isError"] == false
    assert [%{"service" => "deepgram"}] = services["structuredContent"]["items"]
    refute JSON.encode!(services) =~ "private-sentinel"

    models =
      invoke(ctx.endpoint, session, 4, "list_provider_models", %{
        tenant_key: ctx.tenant.key,
        provider: "morse",
        capability: "text_to_speech"
      })
      |> result()

    assert [_ | _] = models["structuredContent"]["items"]
    assert models["isError"] == false

    out_of_range =
      invoke(ctx.endpoint, session, 5, "list_provider_models", %{
        tenant_key: ctx.tenant.key,
        provider: "morse",
        capability: "text_to_speech",
        page: 99
      })
      |> result()

    assert out_of_range["structuredContent"]["error"]["code"] == "page_out_of_range"
  end

  test "directory and source errors match canonical HTTP reads without exposing backend details",
       ctx do
    browser_actor = %{
      ctx.actor
      | credential_kind: :browser_session,
        session_public_id: "33333333-3333-4333-8333-333333333333",
        oauth_grant_public_id: nil,
        delegation: nil
    }

    for {name, suffix, arguments, reason, status, code} <- [
          {"list_flows", "", %{}, :tenant_not_found, 404, "tenant_not_found"},
          {"list_flows", "", %{}, {:private, "storage-sentinel"}, 503,
           "flow_directory_unavailable"},
          {"get_flow", "/missing", %{flow_id: "missing"}, :not_found, 404, "flow_not_found"},
          {"get_flow", "/missing", %{flow_id: "missing"}, {:private, "storage-sentinel"}, 503,
           "flow_directory_unavailable"}
        ] do
      options =
        ctx.calls_options
        |> Keyword.put(:admin_repository, {__MODULE__, {:failure, reason}})
        |> Keyword.put(:flow_repository, {__MODULE__, {:failure, reason}})

      http_options =
        Vxpipe.Gateway.HTTP.Endpoint.init(
          flow_reads: [
            enabled: true,
            browser_auth: {__MODULE__, {:browser, browser_actor}},
            calls_options: options
          ]
        )

      http =
        conn(:get, "/api/tenants/#{ctx.tenant.key}/flows" <> suffix)
        |> Vxpipe.Gateway.HTTP.Endpoint.call(http_options)

      assert http.status == status
      assert JSON.decode!(http.resp_body) == %{"error" => %{"code" => code}}

      endpoint = Keyword.put(ctx.endpoint, :call_options, options)
      session = initialize(endpoint)
      mcp = invoke(endpoint, session, 2, name, Map.put(arguments, :tenant_key, ctx.tenant.key))
      assert mcp.status == 200
      assert %{"isError" => true, "structuredContent" => projected} = result(mcp)
      assert projected == JSON.decode!(http.resp_body)
      refute mcp.resp_body =~ "storage-sentinel"
    end
  end

  test "typed inputs and foreign tenants fail before side effects", ctx do
    session = initialize(ctx.endpoint)

    for {name, arguments, id} <- [
          {"list_flows", %{tenant_key: ctx.tenant.key, page_size: 51}, 2},
          {"get_flow", %{tenant_key: ctx.tenant.key, flow_id: "1", revision: nil}, 3},
          {"create_flow", %{tenant_key: ctx.tenant.key, flow_definition: nil}, 4},
          {"create_flow",
           %{tenant_key: ctx.tenant.key, flow_definition: source(), api_key: "secret"}, 5},
          {"publish_flow_revision", %{tenant_key: ctx.tenant.key, flow_id: "1", revision: "1"},
           6},
          {"list_services", %{tenant_key: ctx.tenant.key, capability: "unsupported"}, 7}
        ] do
      response = invoke(ctx.endpoint, session, id, name, arguments)
      assert %{"error" => %{"code" => -32602}} = JSON.decode!(response.resp_body)
    end

    foreign =
      invoke(ctx.endpoint, session, 8, "create_flow", %{
        tenant_key: "ZZZZZZZZZZZZZZZZ",
        flow_definition: source()
      })
      |> result()

    assert foreign["isError"] == true
    assert foreign["structuredContent"]["error"]["code"] == "authoring_forbidden"
    refute_received {:list_specs, _, _, _}
    refute_received {:bindings, _}
  end

  test "MCP discovery no longer lists the output recognizer and rejects it as a typed input",
       ctx do
    for name <- ["list_services", "list_provider_models"] do
      definition =
        Enum.find(
          Vxpipe.Gateway.MCP.FlowTools.definitions(),
          &(&1.name == name)
        )

      enum = get_in(definition, [:inputSchema, :properties, :capability, :enum])
      assert is_list(enum)
      refute "output_speech_to_text" in enum
    end

    session = initialize(ctx.endpoint)

    for {name, arguments} <- [
          {"list_services", %{tenant_key: ctx.tenant.key, capability: "output_speech_to_text"}},
          {"list_provider_models",
           %{tenant_key: ctx.tenant.key, provider: "morse", capability: "output_speech_to_text"}}
        ] do
      response = invoke(ctx.endpoint, session, 2, name, arguments)
      assert %{"error" => %{"code" => -32_602}} = JSON.decode!(response.resp_body)
    end
  end

  test "an MCP flow authoring the output recognizer is rejected at its authored path", ctx do
    session = initialize(ctx.endpoint)

    source =
      put_in(source(), ["defaults", "capabilities", "output_speech_to_text"], %{
        "provider" => "morse",
        "model" => "morse"
      })

    rejected =
      invoke(ctx.endpoint, session, 2, "create_flow", %{
        tenant_key: ctx.tenant.key,
        flow_definition: source
      })
      |> result()

    assert rejected["isError"] == true

    assert %{
             "code" => "invalid_flow",
             "path" => ["defaults", "capabilities", "output_speech_to_text"]
           } = rejected["structuredContent"]["error"]
  end

  test "HTTP and MCP save and return both model issues and reject a malformed inactive voice",
       ctx do
    source =
      source()
      |> update_in(["defaults", "capabilities"], &Map.delete(&1, "text_to_speech"))
      |> put_in(["participants", "assistant", "guardrails"], %{
        "before_turn" => [%{"question" => "Is this relevant?", "required_answer" => "yes"}]
      })

    base = "/api/tenants/#{ctx.tenant.key}/flows"

    browser_actor = %{
      ctx.actor
      | credential_kind: :browser_session,
        session_public_id: "33333333-3333-4333-8333-333333333333",
        oauth_grant_public_id: nil,
        delegation: nil
    }

    opts = [
      enabled: true,
      browser_auth: {__MODULE__, {:browser, browser_actor}},
      calls_options: ctx.calls_options
    ]

    opts =
      Vxpipe.Gateway.HTTP.Endpoint.init(
        flow_reads: opts,
        flow_authoring:
          Keyword.put(opts, :backend, {Vxpipe.Gateway.FlowAuthoring, ctx.calls_options})
      )

    http = fn method, path, body ->
      conn(method, path, JSON.encode!(body))
      |> put_req_header("content-type", "application/json")
      |> Vxpipe.Gateway.HTTP.Endpoint.call(opts)
    end

    saved = http.(:post, base, %{"source" => source})
    assert saved.status == 201

    %{"flow_id" => id, "revision" => 1, "validation_errors" => errors} =
      JSON.decode!(saved.resp_body)["flow"]

    assert Enum.sort(Enum.map(errors, &{&1["code"], &1["path"]})) == [
             {"missing_model_selection", ["defaults", "capabilities", "decisions"]},
             {"missing_model_selection", ["defaults", "capabilities", "text_to_speech"]}
           ]

    assert Enum.all?(errors, &(Enum.sort(Map.keys(&1)) == ["code", "path", "reason"]))
    fetched = http.(:get, base <> "/" <> id, %{})
    assert fetched.status == 200
    assert JSON.decode!(fetched.resp_body)["flow"]["validation_errors"] == errors
    pub = http.(:post, base <> "/" <> id <> "/revisions/1/publish", %{})
    assert pub.status == 409

    assert %{"code" => "flow_not_publishable", "validation_errors" => ^errors} =
             JSON.decode!(pub.resp_body)["error"]

    session = initialize(ctx.endpoint)

    api = fn i, tool, params ->
      invoke(ctx.endpoint, session, i, tool, Map.put(params, :tenant_key, ctx.tenant.key))
      |> result()
    end

    assert %{"structuredContent" => %{"validation_errors" => ^errors}} =
             api.(2, "get_flow", %{flow_id: id, revision: 1})

    assert %{"structuredContent" => %{"validation_errors" => ^errors, "flow_id" => other}} =
             api.(3, "create_flow", %{flow_definition: source})

    assert %{
             "isError" => true,
             "structuredContent" => %{
               "error" => %{"code" => "flow_not_publishable", "validation_errors" => ^errors}
             }
           } = api.(4, "publish_flow_revision", %{flow_id: other, revision: 1})

    invalid =
      source
      |> put_in(["defaults", "model_type"], "speech_to_speech")
      |> put_in(["defaults", "capabilities", "speech_to_speech"], %{
        "provider" => "morse",
        "model" => "morse"
      })
      |> put_in(["defaults", "capabilities", "text_to_speech"], %{
        "provider" => "google",
        "model" => "gemini-3.1-flash-tts-preview"
      })
      |> update_in(["participants", "assistant"], &Map.delete(&1, "guardrails"))

    saved = http.(:post, base, %{"source" => invalid})
    assert saved.status == 422

    assert %{
             "code" => "invalid_flow",
             "path" => ["defaults", "capabilities", "text_to_speech", "options", "voice"]
           } = JSON.decode!(saved.resp_body)["error"]

    assert %{
             "isError" => true,
             "structuredContent" => %{
               "error" => %{
                 "code" => "invalid_flow",
                 "path" => ["defaults", "capabilities", "text_to_speech", "options", "voice"]
               }
             }
           } = api.(5, "create_flow", %{flow_definition: invalid})
  end

  def authenticate(conn, {:browser, actor}), do: {:ok, conn, actor}
  def authenticate(actor, _secret), do: {:ok, actor}

  def next_revision({:failure, reason}, _tenant, _id), do: {:error, reason}

  def list_flows({:failure, reason}, _tenant, _limit, _offset), do: {:error, reason}

  def list_flows(owner, tenant, limit, offset) do
    send(owner, {:list_specs, tenant, limit, offset})

    summary = %FlowSummary{
      id: "3",
      name: "not in MCP projection",
      latest_revision: 2,
      published_revision: 1,
      call_count: 99,
      updated_at: ~U[2026-10-15 00:00:00Z]
    }

    {:ok,
     {%Tenant{key: tenant, name: "Fixture", inserted_at: ~U[2026-10-15 00:00:00Z]}, [summary], 3}}
  end

  def list_bindings(owner, tenant) do
    send(owner, {:bindings, tenant})

    {:ok,
     %{
       tenant: %{key: tenant, name: "Fixture"},
       bindings: [
         %{
           provider: "deepgram",
           name: "deepgram",
           source: :tenant,
           status: :connected,
           credential_id: "private-sentinel",
           platform_available: false,
           saved_fields: ["api_key"],
           last_validated_at: nil
         }
       ]
     }}
  end

  def list(_owner, _tenant), do: {:ok, []}

  defp source,
    do: %{
      "schema_version" => "20261128.01",
      "defaults" => %{
        "model_type" => "llm",
        "capabilities" => %{
          "speech_to_text" => %{"provider" => "morse", "model" => "morse"},
          "model_inference" => %{"provider" => "fixture", "model" => "test"},
          "text_to_speech" => %{"provider" => "morse", "model" => "morse"}
        }
      },
      "incoming_call" => %{"caller" => "caller", "handled_by" => "assistant"},
      "participants" => %{
        "caller" => %{
          "type" => "human",
          "connection" => %{"service" => "web", "mode" => "receive", "admission" => "start_call"}
        },
        "assistant" => %{"type" => "agent", "prompt" => "Help."}
      }
    }

  defp result(response), do: JSON.decode!(response.resp_body)["result"]

  defp initialize(endpoint) do
    response =
      request(endpoint, nil, 1, "initialize", %{
        protocolVersion: @version,
        capabilities: %{},
        clientInfo: %{name: "fixture", version: "1"}
      })

    assert response.status == 200
    [session] = get_resp_header(response, "mcp-session-id")

    Vxpipe.Gateway.Test.MCPSession.close_on_exit(response)

    session
  end

  defp invoke(endpoint, session, id, name, arguments),
    do: request(endpoint, session, id, "tools/call", %{name: name, arguments: arguments})

  defp request(endpoint, session, id, method, params) do
    conn =
      conn(
        :post,
        "https://localhost/mcp",
        JSON.encode!(%{jsonrpc: "2.0", id: id, method: method, params: params})
      )
      |> put_req_header("authorization", "Bearer synthetic")
      |> put_req_header("content-type", "application/json")
      |> put_req_header("mcp-protocol-version", @version)

    conn = if session, do: put_req_header(conn, "mcp-session-id", session), else: conn
    Endpoint.call(conn, Endpoint.init(endpoint))
  end
end
