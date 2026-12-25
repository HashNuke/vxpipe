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
  @flow_tools ~w(list_flows get_flow describe_flow_schema validate_flow create_flow update_flow publish_flow_revision list_services list_provider_models list_flow_tools list_flow_destinations list_flow_connections list_flow_numbers list_flow_voices)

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

  test "invalid definition envelopes cannot create a revision", ctx do
    session = initialize(ctx.endpoint)
    args = %{tenant_key: ctx.tenant.key}
    valid = Map.put(args, :flow_definition, source())

    invalid = [
      args,
      %{valid | flow_definition: []},
      Map.put(args, :source, source()),
      Map.put(args, :flow_spec, source()),
      Map.put(valid, :source, source()),
      Map.put(valid, :flow_spec, source())
    ]

    for {body, id} <- Enum.with_index(invalid, 2) do
      assert %{"error" => %{"code" => -32602}} =
               invoke(ctx.endpoint, session, id, "create_flow", body).resp_body |> JSON.decode!()
    end

    assert %{"flow_id" => "1", "revision" => 1} =
             result(invoke(ctx.endpoint, session, 2 + length(invalid), "create_flow", valid))[
               "structuredContent"
             ]
  end

  test "dry runs validate the saved head without consuming revisions or returning source", ctx do
    session = initialize(ctx.endpoint)
    args = %{tenant_key: ctx.tenant.key, flow_definition: source()}
    run = fn id, name, input -> invoke(ctx.endpoint, session, id, name, input) |> result() end
    check = run.(2, "validate_flow", args)

    assert %{
             "isError" => false,
             "structuredContent" => %{
               "validation_errors" => [],
               "validation_warnings" => [],
               "can_save" => true
             }
           } = check

    refute inspect(check) =~ "Help."

    assert check["structuredContent"]["effective"]["record_audio"] == false
    assert check["structuredContent"]["effective"]["max_duration_ms"] == 1_800_000
    assert check["structuredContent"]["effective"]["attempt_timeout_ms"] == 30_000
    assert %{"flow_id" => id, "revision" => 1} = run.(4, "create_flow", args)["structuredContent"]
    assert id == "1"
    edit = Map.merge(args, %{flow_id: id, base_revision: 1})
    assert run.(5, "validate_flow", edit)["isError"] == false
    assert run.(6, "validate_flow", %{edit | base_revision: 2})["isError"]

    assert %{"error" => %{"code" => -32602}} =
             JSON.decode!(
               invoke(ctx.endpoint, session, 7, "validate_flow", Map.delete(edit, :base_revision)).resp_body
             )

    assert run.(8, "update_flow", edit)["structuredContent"]["revision"] == 2
  end

  test "schema advertises current portable fields and a valid web example", ctx do
    session = initialize(ctx.endpoint)
    args = %{tenant_key: ctx.tenant.key}
    run = fn id, name, input -> invoke(ctx.endpoint, session, id, name, input) |> result() end
    assert %{"structuredContent" => schema} = run.(2, "describe_flow_schema", args)
    assert schema["schema_version"] == Vxpipe.CallEngine.Flow.schema_version()
    assert "transfer_notice" in schema["sections"]["human"]["fields"]

    assert %{"fallback" => "optional participant ID of one agent or a different staff phone"} =
             schema["sections"]["call"]["constraints"]["incoming_call.phone_handler"]

    assert %{"min" => 5000, "max" => 60000, "step" => 1000} =
             schema["sections"]["human"]["connection"]["ring_timeout_ms"]

    assert "prompt_mentions" in schema["sections"]["agent"]["fields"]

    assert %{
             "retry_mode" => %{"values" => ["agent", "automatic"], "default" => "agent"},
             "retry_limit" => %{"min" => 0, "default" => 1}
           } = schema["sections"]["agent"]["data_request"]["settings"]

    assert run.(3, "validate_flow", Map.put(args, :flow_definition, schema["example"]))[
             "structuredContent"
           ]["validation_errors"] == []

    section = run.(4, "describe_flow_schema", Map.put(args, :section, "entry"))
    assert Map.keys(section["structuredContent"]["sections"]) == ["entry"]
    unsupported = run.(5, "describe_flow_schema", Map.put(args, :schema_version, "old"))

    assert unsupported["structuredContent"]["error"]["supported_version"] ==
             schema["schema_version"]
  end

  test "advertised transfer and duration bounds match authoring validation", ctx do
    session = initialize(ctx.endpoint)
    args = %{tenant_key: ctx.tenant.key}
    schema = invoke(ctx.endpoint, session, 2, "describe_flow_schema", args) |> result()
    constraints = schema["structuredContent"]["sections"]["call"]["constraints"]

    for field <- ["limits.max_duration_ms", "transfer_policy.attempt_timeout_ms"] do
      %{"min" => low, "max" => high} = constraints[field]
      [section, key] = String.split(field, ".")

      for {value, invalid?} <- [{low - 1, true}, {low, false}, {high, false}, {high + 1, true}] do
        source = Map.put(source(), section, %{key => value})

        response =
          invoke(
            ctx.endpoint,
            session,
            System.unique_integer([:positive]),
            "validate_flow",
            Map.put(args, :flow_definition, source)
          )
          |> result()

        assert response["isError"] == invalid?
        if invalid?, do: assert(response["structuredContent"]["error"]["path"] == [section, key])
      end
    end
  end

  test "schema and validation reject foreign tenants", ctx do
    session = initialize(ctx.endpoint)
    args = %{tenant_key: "ZZZZZZZZZZZZZZZZ"}

    for {tool, input} <- [
          {"describe_flow_schema", args},
          {"validate_flow", Map.put(args, :flow_definition, source())}
        ] do
      response =
        invoke(ctx.endpoint, session, System.unique_integer([:positive]), tool, input) |> result()

      assert response["isError"]
      refute inspect(response) =~ "Help."
    end
  end

  test "validation flags unavailable receivers without exposing destinations", ctx do
    binding = %{
      type: "platform",
      tool: "data_request",
      settings: %{
        url: "https://example.org/private-receiver",
        export_approved: true,
        success_field: %{section: "crm", variable: "found"}
      }
    }

    source =
      source()
      |> Map.put("name", "Test")
      |> Map.put("call_variables", %{
        sections: %{crm: %{schema: %{type: "object", properties: %{found: %{type: "boolean"}}}}}
      })
      |> put_in(["participants", "assistant", "variable_permissions"], %{"crm" => ["read"]})
      |> put_in(["participants", "assistant", "tools"], %{data_request: binding})

    response =
      invoke(ctx.endpoint, initialize(ctx.endpoint), 2, "validate_flow", %{
        tenant_key: ctx.tenant.key,
        flow_definition: source
      })
      |> result()

    assert %{
             "can_save" => true,
             "publication_blockers" => [
               %{"path" => ["participants", "assistant", "tools", "data_request", "settings"]}
             ]
           } = response["structuredContent"]

    refute inspect(response) =~ "private-receiver"

    definition =
      Enum.find(Vxpipe.Gateway.MCP.FlowTools.definitions(), &(&1.name == "validate_flow"))

    assert definition.annotations.openWorldHint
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

  test "an author saves and edits a draft using discovered tool and model identifiers", ctx do
    session = initialize(ctx.endpoint)

    call = fn name, args ->
      response =
        invoke(
          ctx.endpoint,
          session,
          System.unique_integer([:positive]),
          name,
          Map.put(args, :tenant_key, ctx.tenant.key)
        )

      assert %{"isError" => false, "structuredContent" => content} = result(response)
      content
    end

    tools = call.("list_flow_tools", %{})
    hangup = Enum.find(tools["items"], &(&1["tool"] == "hangup"))
    assert hangup["type"] == "platform"

    model =
      call.("list_provider_models", %{provider: "morse", capability: "text_to_speech"})["items"]
      |> hd()

    source =
      put_in(source(), ["defaults", "capabilities", "text_to_speech", "model"], model["id"])

    assert %{"flow_id" => id, "validation_errors" => []} =
             call.("create_flow", %{flow_definition: source})

    updated =
      put_in(source, ["participants", "assistant", "tools"], %{
        "hangup" => Map.take(hangup, ["type", "tool"])
      })

    assert %{"revision" => 2, "validation_errors" => []} =
             call.("update_flow", %{flow_id: id, base_revision: 1, flow_definition: updated})

    assert %{"flow_definition" => ^updated} = call.("get_flow", %{flow_id: id})

    assert [_ | _] =
             call.("list_provider_models", %{provider: "openai", capability: "decisions"})[
               "items"
             ]
  end

  test "catalog projections omit private rows and return usable connection and URL fields", ctx do
    opts =
      Keyword.merge(ctx.calls_options,
        admin_repository: {__MODULE__, ctx.tenant},
        telephony_service_repository: {__MODULE__, ctx.tenant},
        data_destination_repository: {__MODULE__, :destinations},
        mcp_connection_repository: {__MODULE__, {:connections, self()}}
      )

    endpoint = Keyword.put(ctx.endpoint, :call_options, opts)
    session = initialize(endpoint)

    read = fn name ->
      response =
        invoke(endpoint, session, System.unique_integer([:positive]), name, %{
          tenant_key: ctx.tenant.key
        })

      refute response.resp_body =~ "private-sentinel"
      assert %{"isError" => false, "structuredContent" => %{"items" => items}} = result(response)
      items
    end

    assert [%{"url" => "https://example.org/check"} = dest] = read.("list_flow_destinations")
    assert map_size(dest) == 1

    assert [
             %{
               "service" => "asterisk_" <> id,
               "connection_type" => "sip",
               "sip_credential_id" => id
             }
           ] = read.("list_flow_connections")

    refute_received :read_catalog
    items = read.("list_flow_tools")

    assert [%{"integration" => "books", "tool" => "search_books"} = search] =
             Enum.filter(items, &(&1["type"] == "mcp"))

    assert_received :read_catalog
    refute_received :read_catalog

    source =
      put_in(source(), ["participants", "assistant", "tools"], %{
        "lookup" => Map.take(search, ["type", "integration", "tool"])
      })

    saved =
      invoke(endpoint, session, 14, "create_flow", %{
        tenant_key: ctx.tenant.key,
        flow_definition: source
      })

    assert %{"validation_errors" => []} = result(saved)["structuredContent"]
    read.("list_services")
  end

  test "all resource reads reject foreign tenants before any catalog request", ctx do
    session = initialize(ctx.endpoint)

    for {name, args} <- [
          {"list_flow_numbers", %{service: "telnyx"}},
          {"list_flow_connections", %{}},
          {"list_flow_tools", %{}},
          {"list_flow_destinations", %{}},
          {"list_flow_voices",
           %{provider: "deepgram", capability: "text_to_speech", model: "test"}}
        ] do
      response =
        invoke(
          ctx.endpoint,
          session,
          System.unique_integer([:positive]),
          name,
          Map.put(args, :tenant_key, "ZZZZZZZZZZZZZZZZ")
        )

      assert %{
               "isError" => true,
               "structuredContent" => %{"error" => %{"code" => "authoring_forbidden"}}
             } = result(response)
    end

    refute_received {:bindings, _}
  end

  test "a named speech account resolves a voice for a new flow and handles an unknown ID", ctx do
    session = initialize(ctx.endpoint)

    args = %{
      tenant_key: ctx.tenant.key,
      provider: "morse_code_api",
      model: "morse_v1",
      capability: "text_to_speech",
      credential_name: "speech"
    }

    response = invoke(ctx.endpoint, session, 2, "list_flow_voices", args)

    assert %{"items" => [%{"id" => voice, "name" => _}], "next_cursor" => nil} =
             result(response)["structuredContent"]

    refute response.resp_body =~ "private-sentinel"

    selection =
      args
      |> Map.take([:provider, :model, :credential_name])
      |> Map.put(:options, %{voice: voice})

    source = put_in(source(), ["defaults", "capabilities", "text_to_speech"], selection)

    assert %{"validation_errors" => []} =
             result(
               invoke(ctx.endpoint, session, 3, "create_flow", %{
                 tenant_key: ctx.tenant.key,
                 flow_definition: source
               })
             )["structuredContent"]

    absent =
      invoke(ctx.endpoint, session, 4, "list_flow_voices", Map.put(args, :voice_id, "missing"))

    assert %{"error" => %{"code" => "voice_not_found"}} = result(absent)["structuredContent"]
  end

  test "carrier pages expose only number and availability for flow writers", ctx do
    directory =
      Keyword.merge(ctx.calls_options,
        admin_repository: {__MODULE__, ctx.tenant},
        provider_credential_repository: {__MODULE__, :telnyx},
        telephony_service_repository: {__MODULE__, ctx.tenant}
      )

    endpoint = Keyword.put(ctx.endpoint, :call_options, directory)

    response =
      invoke(endpoint, initialize(endpoint), 2, "list_flow_connections", %{
        tenant_key: ctx.tenant.key
      })

    refute response.resp_body =~ "private-sentinel"

    login =
      Enum.find(
        result(response)["structuredContent"]["items"],
        &(&1["sip_credential_id"] == "22222222-2222-4222-8222-222222222222")
      )

    assert login["service"] == "phone"

    service = [
      scope: {:tenant, ctx.tenant.key},
      id: "phone",
      provider: :telnyx,
      api_key: "private-sentinel",
      public_key: Base.encode64(:binary.copy(<<1>>, 32)),
      provider_connection_id: "connection",
      ingress_key: "test-ingress",
      outbound_number: "+15550001000"
    ]

    options =
      Vxpipe.Gateway.TestTelephonyServiceRepository.options([service]) ++
        [
          flow_repository: {__MODULE__, :assignments},
          number_reader: fn _, %{page: "next"} ->
            {:ok,
             %{
               numbers: [
                 %{id: "private-sentinel", name: "private-sentinel", number: "+15550001000"}
               ],
               next_page: nil
             }}
          end
        ]

    endpoint = Keyword.put(ctx.endpoint, :call_options, options)

    response =
      invoke(endpoint, initialize(endpoint), 2, "list_flow_numbers", %{
        tenant_key: ctx.tenant.key,
        service: login["service"],
        cursor: "next"
      })

    refute response.resp_body =~ "private-sentinel"

    assert result(response)["structuredContent"] == %{
             "items" => [%{"number" => "+15550001000", "available" => false}],
             "next_cursor" => nil
           }

    reader = %{ctx.actor | assigned_tenants: %{ctx.tenant.key => :read}}
    refute Enum.any?(Vxpipe.Gateway.MCP.Tools.list(reader), &(&1.name == "list_flow_numbers"))
  end

  test "missing SIP directories fail closed instead of reporting an empty inventory", ctx do
    for binding <- [self(), :telnyx] do
      options =
        Keyword.merge(ctx.calls_options,
          admin_repository: {__MODULE__, ctx.tenant},
          provider_credential_repository: {__MODULE__, binding},
          telephony_service_repository: nil
        )

      endpoint = Keyword.put(ctx.endpoint, :call_options, options)

      response =
        invoke(endpoint, initialize(endpoint), 2, "list_flow_connections", %{
          tenant_key: ctx.tenant.key
        })

      assert %{"error" => %{"code" => "flow_catalog_unavailable"}} =
               result(response)["structuredContent"]
    end
  end

  test "missing and inaccessible authoring bindings have indistinguishable public failures" do
    for {tool, hidden} <- [
          {"list_flow_numbers", :phone_numbers_unavailable},
          {"list_flow_voices", :provider_service_forbidden},
          {"list_flow_voices", :voice_catalog_credentials_rejected}
        ] do
      assert Vxpipe.Gateway.MCP.Tools.error(tool, hidden) ==
               Vxpipe.Gateway.MCP.Tools.error(tool, :provider_credential_unavailable)
    end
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
               %{
                 "flow_id" => "3",
                 "name" => "Reception",
                 "latest_revision" => 2,
                 "published_revision" => 1
               }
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

    saved = http.(:post, base, %{"flow_definition" => source})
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

    saved = http.(:post, base, %{"flow_definition" => invalid})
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
      name: "Reception",
      latest_revision: 2,
      published_revision: 1,
      call_count: 99,
      updated_at: ~U[2026-10-15 00:00:00Z]
    }

    {:ok,
     {%Tenant{key: tenant, name: "Fixture", inserted_at: ~U[2026-10-15 00:00:00Z]}, [summary], 3}}
  end

  def sip_directory(_, _, "parent", false),
    do:
      {:ok,
       [
         %{
           id: "22222222-2222-4222-8222-222222222222",
           service: "phone",
           username: "private-sentinel"
         }
       ]}

  def list_bindings(:telnyx, tenant) do
    {:ok,
     %{
       tenant: %{key: tenant, name: "Library"},
       bindings: [
         %{
           provider: "telnyx",
           name: "telnyx",
           source: :tenant,
           status: :connected,
           credential_id: "parent",
           platform_available: false,
           saved_fields: [],
           last_validated_at: nil
         }
       ]
     }}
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

  def list_number_assignments(:assignments, _, [number]),
    do: {:ok, [%{number: number, flow_id: "3", name: "private-sentinel"}]}

  def with_active(_owner, _tenant, _requirements, operation), do: operation.()

  def resolve(_, tenant, "morse_code_api", "speech") do
    {:ok,
     %Calls.ResolvedProviderCredential{
       credential: %Calls.ProviderCredential{
         id: "credential-1",
         tenant_key: tenant,
         owner: {:tenant, tenant},
         provider: "morse_code_api",
         name: "speech",
         auth_kind: "api_key"
       },
       payload: %{"api_key" => "private-sentinel"}
     }}
  end

  def list_services(tenant, _key), do: {:ok, {tenant, [], [], false}}
  def list_telephony_applications(tenant, _key), do: {:ok, {tenant, [], [], false}}

  def sip_accounts(tenant, {:list, key}) when tenant.key == key do
    id = "11111111-1111-4111-8111-111111111111"

    {:ok,
     [
       %{
         id: id,
         service: "asterisk_" <> id,
         name: "Library",
         extension: "private-sentinel",
         username: "private-sentinel"
       }
     ]}
  end

  def list(:destinations, tenant),
    do: [
      %{tenant: tenant, id: "private-sentinel", url: "https://example.org/check"},
      %{tenant: "other", url: "private-sentinel"},
      %{tenant: tenant, url: "https://example.org/hook?token=private-sentinel"}
    ]

  def list({:connections, owner}, tenant) do
    send(owner, :read_catalog)

    record = %{
      tenant_key: tenant,
      id: "books",
      server_name: "Library",
      generation: 1,
      status: "connected",
      endpoint: "private-sentinel",
      catalog: [%{"name" => "search_books", "inputSchema" => %{"type" => "object"}}]
    }

    {:ok, [record, %{record | tenant_key: :platform, id: "private-sentinel"}]}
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
