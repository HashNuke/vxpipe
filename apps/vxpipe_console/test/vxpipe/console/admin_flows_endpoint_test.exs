defmodule Vxpipe.Console.AdminFlowsEndpointTest do
  use ExUnit.Case, async: false

  import Phoenix.ConnTest

  alias Vxpipe.Calls.{FlowSummary, Tenant}
  alias Vxpipe.Console.Test.FakeUserIdentity

  @endpoint Vxpipe.Console.Endpoint
  @tenant_key "AAAAAAAAAAAAAAAA"

  setup do
    original_calls = Application.fetch_env!(:vxpipe_calls, Vxpipe.Calls)
    original_backend = Application.get_env(:vxpipe_console, :user_identity_backend)
    mount = @endpoint.config(:gateway_mount)

    Phoenix.Config.put(
      @endpoint,
      :gateway_mount,
      put_in(mount, [:endpoint, :router, :flow_reads, :enabled], true)
    )

    on_exit(fn ->
      Phoenix.Config.put(@endpoint, :gateway_mount, mount)
      Application.put_env(:vxpipe_calls, Vxpipe.Calls, original_calls)

      if original_backend,
        do: Application.put_env(:vxpipe_console, :user_identity_backend, original_backend),
        else: Application.delete_env(:vxpipe_console, :user_identity_backend)
    end)

    Application.put_env(:vxpipe_console, :user_identity_backend, FakeUserIdentity)
    :ok
  end

  test "returns one tenant-scoped flow page to an installation operator" do
    tenant = %Tenant{
      key: @tenant_key,
      name: "Example tenant",
      inserted_at: ~U[2026-09-17 01:00:00Z]
    }

    flows = [
      %FlowSummary{
        id: "delivery-rescheduling",
        name: "Delivery rescheduling",
        latest_revision: 4,
        published_revision: 3,
        call_count: 5,
        updated_at: ~U[2026-09-17 03:00:00Z]
      }
    ]

    configure_admin_repository({:ok, {tenant, flows, 26}})

    conn =
      authenticate()
      |> recycle()
      |> get("/admin/api/tenants/#{@tenant_key}/flows?page=2")

    assert json_response(conn, 200) == %{
             "tenant" => %{"key" => @tenant_key, "name" => "Example tenant", "timezone" => "UTC"},
             "flows" => [
               %{
                 "id" => "delivery-rescheduling",
                 "name" => "Delivery rescheduling",
                 "latest_revision" => 4,
                 "published_revision" => 3,
                 "call_count" => 5,
                 "updated_at" => "2026-09-17T03:00:00Z"
               }
             ],
             "pagination" => %{
               "page" => 2,
               "page_size" => 25,
               "total" => 26,
               "total_pages" => 2
             }
           }

    assert_received {:operator_flows_requested, @tenant_key, 25, 25}
  end

  test "distinguishes missing tenant, unavailable storage, invalid pages, and anonymous access" do
    configure_admin_repository({:error, :tenant_not_found})

    missing =
      authenticate() |> recycle() |> https_get("/admin/api/tenants/BBBBBBBBBBBBBBBB/flows")

    assert json_response(missing, 404) == %{"error" => %{"code" => "tenant_not_found"}}
    assert_received {:operator_flows_requested, "BBBBBBBBBBBBBBBB", 25, 0}

    configure_admin_repository({:error, :database_unavailable})

    unavailable =
      authenticate() |> recycle() |> https_get("/admin/api/tenants/#{@tenant_key}/flows")

    assert json_response(unavailable, 503) == %{
             "error" => %{"code" => "flow_directory_unavailable"}
           }

    assert_received {:operator_flows_requested, @tenant_key, 25, 0}

    configure_admin_repository(
      {:ok,
       {%Tenant{key: @tenant_key, name: "Example", inserted_at: ~U[2026-09-17 01:00:00Z]}, [], 0}}
    )

    invalid =
      authenticate()
      |> recycle()
      |> get("/admin/api/tenants/#{@tenant_key}/flows?page[]=1")

    assert json_response(invalid, 422) == %{"error" => %{"code" => "invalid_page"}}
    refute_received {:operator_flows_requested, _, _, _}

    anonymous = https_get("/admin/api/tenants/#{@tenant_key}/flows")
    assert json_response(anonymous, 401) == %{"error" => %{"code" => "session_required"}}
  end

  test "canonical spec directory shares the browser schema and rejects explicit invalid credentials" do
    configure_admin_repository(
      {:ok,
       {%Tenant{
          key: @tenant_key,
          name: "Example",
          inserted_at: ~U[2026-10-15 00:00:00Z]
        }, [], 0}}
    )

    auth = authenticate()

    legacy =
      auth
      |> recycle()
      |> https_get("/admin/api/tenants/#{@tenant_key}/flows")
      |> json_response(200)

    path = "/api/tenants/#{@tenant_key}/flows"
    assert auth |> recycle() |> https_get(path) |> json_response(200) == legacy
    assert_received {:operator_flows_requested, @tenant_key, 25, 0}
    assert_received {:operator_flows_requested, @tenant_key, 25, 0}

    invalid =
      auth
      |> recycle()
      |> Plug.Conn.put_req_header("authorization", "Basic invalid")
      |> https_get(path)

    assert json_response(invalid, 401)["error"]["code"] == "invalid_api_key"
    assert json_response(https_get(path), 401)["error"]["code"] == "session_required"
    refute_received {:operator_flows_requested, _, _, _}
  end

  describe "editor authoring" do
    setup do
      alias Vxpipe.Persistence.{Repo, CredentialStore, FlowStore}
      if Process.whereis(Repo) == nil, do: start_supervised!(Repo)
      owner = Ecto.Adapters.SQL.Sandbox.start_owner!(Repo, shared: true)
      on_exit(fn -> Ecto.Adapters.SQL.Sandbox.stop_owner(owner) end)
      settings = Application.fetch_env!(:vxpipe_calls, Vxpipe.Calls)

      options = [
        credential_repository: {CredentialStore, Repo},
        flow_repository: {FlowStore, Repo},
        registries: %{host_tools: %{}}
      ]

      Application.put_env(:vxpipe_calls, Vxpipe.Calls, Keyword.merge(settings, options))
      mount = @endpoint.config(:gateway_mount)
      on_exit(fn -> Phoenix.Config.put(@endpoint, :gateway_mount, mount) end)

      Phoenix.Config.put(
        @endpoint,
        :gateway_mount,
        Vxpipe.Gateway.HTTP.Mount.init(
          flow_reads: [
            enabled: true,
            browser_auth: {Vxpipe.Console.ProductAPIAuthentication, []}
          ],
          flow_authoring: [
            enabled: true,
            browser_auth: {Vxpipe.Console.ProductAPIAuthentication, []}
          ]
        )
      )

      {:ok, tenant, _} = Vxpipe.Calls.bootstrap_tenant("Editor tenant", [:admin])
      {:ok, other, _} = Vxpipe.Calls.bootstrap_tenant("Other editor tenant", [:admin])
      %{tenant: tenant, other: other, authenticated: authenticate()}
    end

    for {provider, model} <- [
          {"google", "gemini-3.5-flash-lite"},
          {"openai", "gpt-6-luna"},
          {"deepseek", "deepseek-flash"},
          {"fireworks", "accounts/fireworks/models/nemotron-lightning-3p5-30b-a3b"},
          {"openrouter", "google/gemini-3.5-flash-lite"},
          {"zenmux", "openai/gpt-4o"}
        ] do
      test "editor saves and publishes modern #{provider} without inference", %{
        tenant: tenant,
        authenticated: auth
      } do
        alias Vxpipe.Persistence.{CredentialKeyring, ProviderCredentialStore, Repo}
        provider = unquote(provider)

        {:ok, keyring} =
          CredentialKeyring.new("modern-editor", %{
            "modern-editor" => :crypto.strong_rand_bytes(32)
          })

        settings = Application.fetch_env!(:vxpipe_calls, Vxpipe.Calls)

        Application.put_env(
          :vxpipe_calls,
          Vxpipe.Calls,
          Keyword.put(
            settings,
            :provider_credential_repository,
            {ProviderCredentialStore, [repo: Repo, keyring: keyring]}
          )
        )

        assert {:ok, _credential} =
                 Vxpipe.Calls.ProviderCredentials.provision(
                   tenant.key,
                   provider,
                   "modern",
                   "api_key",
                   %{"api_key" => "synthetic-editor-private-marker"},
                   []
                 )

        observer = {__MODULE__, make_ref()}

        :ok =
          :telemetry.attach(
            observer,
            [:req_llm, :request, :start],
            fn _event, _measurements, _metadata, owner -> send(owner, :authoring_inference) end,
            self()
          )

        on_exit(fn -> :telemetry.detach(observer) end)

        source =
          put_in(editor_source(), ["defaults", "capabilities", "model_inference"], %{
            "provider" => provider,
            "model" => unquote(model),
            "credential_name" => "modern"
          })

        path = "/api/tenants/#{tenant.key}/flows"
        saved = write(auth, :post, path, %{"flow_definition" => source}) |> json_response(201)
        id = saved["flow"]["flow_id"]

        published =
          write(auth, :post, path <> "/#{id}/revisions/1/publish", %{}) |> json_response(200)

        assert published["flow"]["published"]
        assert {:ok, revision} = Vxpipe.Calls.fetch_flow(tenant.key, id, 1)
        assert revision.compiled_metadata["agent_protocol"]["version"] == "mode_message_v1"
        assert revision.source == source
        refute inspect(published) =~ "synthetic-editor-private-marker"

        for invalid <- [
              put_in(source, ["defaults", "capabilities", "model_inference", "options"], %{
                "max_tokens" => "invalid"
              }),
              put_in(
                source,
                ["defaults", "capabilities", "model_inference", "credential_name"],
                "missing"
              )
            ] do
          rejected =
            write(auth, :put, path <> "/#{id}", %{"flow_definition" => invalid})
            |> json_response(422)

          assert rejected["error"]["path"] != []
          current = auth |> recycle() |> https_get(path <> "/#{id}") |> json_response(200)
          assert current["flow"]["latest_revision"] == 1
          assert current["flow"]["published_revision"] == 1
          assert current["flow"]["flow_definition"] == source
        end

        refute_received :authoring_inference
      end
    end

    for action <- [:update, :publish] do
      test "legacy #{action} uses shared write authority without an extra read grant", %{
        tenant: tenant
      } do
        source = editor_source()

        assert {:ok, stored} =
                 Vxpipe.Calls.save_authorized_flow(
                   FakeUserIdentity.principal(),
                   tenant.key,
                   source
                 )

        grants = MapSet.new(["flows.write"])
        writer = %{FakeUserIdentity.principal() | grants: grants, all_tenant_actions: grants}
        assert {:error, :forbidden} = Vxpipe.Calls.authorize_flows(writer, :read, tenant.key)
        assert :ok = Vxpipe.Calls.authorize_flows(writer, :write, tenant.key)

        params = %{"tenant_key" => tenant.key, "id" => stored.flow_id, "revision" => "1"}
        body = if unquote(action) == :update, do: %{"flow_definition" => source}, else: %{}

        conn =
          Plug.Test.conn(:post, "/legacy-spec", body) |> Plug.Conn.assign(:user_principal, writer)

        response =
          apply(Vxpipe.Console.AdminFlowAuthoringController, unquote(action), [conn, params])

        expected = if unquote(action) == :update, do: 201, else: 200
        assert json_response(response, expected)["flow"]["flow_definition"] == source
      end
    end

    test "canonical spec writes share the session and API-key contract", %{
      tenant: tenant,
      authenticated: auth
    } do
      path = "/api/tenants/#{tenant.key}/flows"
      source = editor_source()
      {:ok, key} = Vxpipe.Calls.issue_api_key(tenant.key, "canonical writer", [:admin])

      session_result =
        write(auth, :post, path, %{"flow_definition" => source}) |> json_response(201)

      key_result =
        build_conn()
        |> Plug.Conn.put_req_header("authorization", "Bearer " <> key.secret)
        |> post("https://localhost" <> path, %{"flow_definition" => source})
        |> json_response(201)

      for result <- [session_result, key_result] do
        assert result["flow"]["revision"] == 1
        assert result["flow"]["published"] == false
        refute Map.has_key?(result["flow"], "flow_definition")
        refute Map.has_key?(result["flow"], "source")
        id = result["flow"]["flow_id"]
        assert {:ok, stored} = Vxpipe.Calls.fetch_flow(tenant.key, id, 1)
        assert stored.source == source
      end
    end

    test "canonical browser writes return forbidden for a session without write permission", %{
      tenant: tenant,
      authenticated: auth
    } do
      previous = Application.fetch_env(:vxpipe_console, :navigation_test_principal)

      on_exit(fn ->
        case previous do
          {:ok, value} -> Application.put_env(:vxpipe_console, :navigation_test_principal, value)
          :error -> Application.delete_env(:vxpipe_console, :navigation_test_principal)
        end
      end)

      principal = %{
        FakeUserIdentity.principal()
        | grants: MapSet.new(),
          all_tenant_actions: MapSet.new()
      }

      Application.put_env(:vxpipe_console, :navigation_test_principal, {:ok, principal})

      Application.put_env(
        :vxpipe_console,
        :user_identity_backend,
        Vxpipe.Console.Test.NavigationIdentity
      )

      denied =
        write(auth, :post, "/api/tenants/#{tenant.key}/flows", %{
          "flow_definition" => editor_source()
        })

      assert json_response(denied, 403)["error"]["code"] == "authoring_forbidden"
    end

    test "canonical reads add voice summaries for session and full tenant credentials",
         %{
           tenant: tenant,
           authenticated: auth
         } do
      source = editor_source()

      created =
        write(auth, :post, "/api/tenants/#{tenant.key}/flows", %{"flow_definition" => source})
        |> json_response(201)

      id = created["flow"]["flow_id"]
      suffix = "/tenants/#{tenant.key}/flows/#{id}?revision=1"
      legacy = auth |> recycle() |> https_get("/admin/api" <> suffix) |> json_response(200)
      {:ok, key} = Vxpipe.Calls.issue_api_key(tenant.key, "source reader", [:admin])

      browser = auth |> recycle() |> https_get("/api" <> suffix)

      machine =
        build_conn()
        |> Plug.Conn.put_req_header("authorization", "Bearer " <> key.secret)
        |> https_get("/api" <> suffix)

      expected =
        put_in(legacy, ["flow", "voice_summaries"], %{
          "participants" => %{},
          "defaults" => %{}
        })

      assert json_response(browser, 200) == expected
      assert json_response(machine, 200) == expected
      refute Map.has_key?(legacy["flow"], "voice_summaries")
      assert legacy["flow"]["flow_definition"] == source
      assert legacy["flow"]["latest_revision"] == 1
      assert legacy["flow"]["published_revision"] == nil
      refute Map.has_key?(created["flow"], "flow_definition")
      refute Map.has_key?(created["flow"], "source")
    end

    test "canonical browser writes enforce CSRF and explicit credentials never fall back", %{
      tenant: tenant,
      authenticated: auth
    } do
      path = "/api/tenants/#{tenant.key}/flows"

      assert_raise Plug.CSRFProtection.InvalidCSRFTokenError, fn ->
        auth
        |> recycle()
        |> then(&%{&1 | private: Map.delete(&1.private, :plug_skip_csrf_protection)})
        |> Plug.Conn.put_req_header("x-csrf-token", "invalid")
        |> post("https://localhost" <> path, %{"flow_definition" => editor_source()})
      end

      denied =
        auth
        |> recycle()
        |> Plug.Conn.put_req_header("authorization", "Bearer invalid")
        |> post("https://localhost" <> path, %{"flow_definition" => editor_source()})

      assert json_response(denied, 401)["error"]["code"] == "invalid_api_key"
    end

    test "creates, publishes, appends and reads immutable tenant-scoped source revisions", %{
      tenant: tenant,
      other: other,
      authenticated: auth
    } do
      path = "/admin/api/tenants/#{tenant.key}/flows"
      source = Map.put(editor_source(), "conversation_languages", ["en-GB", "en-US", "es-MX"])
      created = write(auth, :post, path, %{"flow_definition" => source})
      first = json_response(created, 201)["flow"]
      assert first["revision"] == 1
      refute Map.has_key?(first, "source")
      assert first["flow_definition"] == source
      assert first["validation_errors"] == []
      assert [%{"participant_ref" => "caller", "published" => false}] = first["routes"]
      assert Plug.Conn.get_resp_header(created, "cache-control") == ["private, no-store"]
      id = first["flow_id"]
      assert id =~ ~r/\A[1-9][0-9]*\z/

      published = write(auth, :post, path <> "/#{id}/revisions/1/publish", %{})
      assert json_response(published, 200)["flow"]["published"]

      changed =
        Map.merge(source, %{"name" => "Changed in editor", "conversation_languages" => []})

      second = write(auth, :put, path <> "/#{id}", %{"flow_definition" => changed})
      assert json_response(second, 201)["flow"]["revision"] == 2
      latest = auth |> recycle() |> https_get(path <> "/#{id}") |> json_response(200)
      assert latest["flow"]["flow_definition"] == changed
      assert latest["flow"]["published_revision"] == 1
      assert latest["flow"]["latest_revision"] == 2

      historical =
        auth |> recycle() |> https_get(path <> "/#{id}?revision=1") |> json_response(200)

      assert historical["flow"]["flow_definition"] == source
      assert historical["flow"]["source_digest"] == first["source_digest"]
      assert historical["flow"]["published"]
      assert historical["flow"]["published_revision"] == 1

      foreign = "/admin/api/tenants/#{other.key}/flows/#{id}"

      for response <- [
            auth |> recycle() |> https_get(foreign),
            write(auth, :put, foreign, %{"flow_definition" => source}),
            write(auth, :post, foreign <> "/revisions/1/publish", %{})
          ] do
        assert json_response(response, 404)["error"]["code"] == "flow_not_found"
      end
    end

    test "projects field errors and rejects secret material without returning values", %{
      tenant: tenant,
      authenticated: auth
    } do
      path = "/admin/api/tenants/#{tenant.key}/flows"
      invalid = put_in(editor_source(), ["participants", "assistant", "prompt"], "")
      response = write(auth, :post, path, %{"flow_definition" => invalid})

      assert %{
               "error" => %{
                 "code" => "invalid_flow",
                 "path" => ["participants", "assistant", "prompt"],
                 "reason" => reason
               }
             } = json_response(response, 422)

      assert is_binary(reason)
      private = Map.put(editor_source(), "api_key", "private-editor-sentinel")
      response = write(auth, :post, path, %{"flow_definition" => private})
      assert json_response(response, 422)["error"]["code"] == "private_flow_material"
      refute response.resp_body =~ "private-editor-sentinel"
    end

    test "preserves large integer enums in portable source returned to the editor", %{
      tenant: tenant,
      authenticated: auth
    } do
      source =
        Map.put(editor_source(), "call_variables", %{
          "sections" => %{
            "account" => %{
              "schema" => %{
                "type" => "object",
                "properties" => %{
                  "external_id" => %{"type" => "integer", "enum" => [9_007_199_254_740_993]}
                }
              }
            }
          }
        })

      path = "/admin/api/tenants/#{tenant.key}/flows"
      saved = write(auth, :post, path, %{"flow_definition" => source}) |> json_response(201)
      assert saved["flow"]["flow_definition"] == source
      assert saved["flow"]["validation_errors"] == []
      id = saved["flow"]["flow_id"]
      read = auth |> recycle() |> https_get(path <> "/#{id}") |> json_response(200)
      assert read["flow"]["flow_definition"] == source
    end

    test "identity is generated on creation and cannot be assigned through authoring input", %{
      tenant: tenant,
      authenticated: auth
    } do
      path = "/admin/api/tenants/#{tenant.key}/flows"

      for id <- ["new", "11111111-1111-4111-8111-111111111111"] do
        assert {:error, :not_found} =
                 Vxpipe.Calls.save_authorized_flow(
                   Vxpipe.Calls.InstallationOperator.authority(),
                   tenant.key,
                   editor_source(),
                   flow_id: id
                 )

        response = write(auth, :put, path <> "/" <> id, %{"flow_definition" => editor_source()})
        assert json_response(response, 404)["error"]["code"] == "flow_not_found"
      end

      for field <- ["id", "public_id", "flow_id"] do
        response =
          write(auth, :post, path, %{"flow_definition" => editor_source(), field => "new"})

        assert json_response(response, 400)["error"]["code"] == "invalid_request"
      end
    end

    test "rejects malformed requests and unavailable revisions", %{
      tenant: tenant,
      authenticated: auth
    } do
      path = "/admin/api/tenants/#{tenant.key}/flows"

      created =
        write(auth, :post, path, %{"flow_definition" => editor_source()}) |> json_response(201)

      id = created["flow"]["flow_id"]

      for body <- [
            %{},
            %{"flow_definition" => []},
            %{"flow_definition" => editor_source(), "revision" => 12}
          ] do
        assert write(auth, :post, path, body) |> json_response(400) == %{
                 "error" => %{"code" => "invalid_request"}
               }
      end

      for revision <- ["0", "-1", "x", "2147483648", "1&revision[]=2"] do
        response = auth |> recycle() |> https_get(path <> "/#{id}?revision=#{revision}")
        assert json_response(response, 400)["error"]["code"] == "invalid_request"
      end

      assert auth |> recycle() |> https_get(path <> "/#{id}?revision=99") |> json_response(404) ==
               %{"error" => %{"code" => "flow_not_found"}}

      response = write(auth, :post, path <> "/#{id}/revisions/1/publish", %{"unexpected" => true})
      assert json_response(response, 400)["error"]["code"] == "invalid_request"
    end

    test "editor lookups return only effective credential names and tenant application choices",
         %{tenant: tenant, other: other, authenticated: auth} do
      alias Vxpipe.Calls.{
        InstallationOperator,
        OperatorTelephonyApplications,
        ProviderCredentials
      }

      alias Vxpipe.Persistence.{
        AdminStore,
        CredentialKeyring,
        ProviderCredentialStore,
        Repo,
        TelephonyServiceStore
      }

      {:ok, keyring} =
        CredentialKeyring.new("editor", %{"editor" => :crypto.strong_rand_bytes(32)})

      settings = Application.fetch_env!(:vxpipe_calls, Vxpipe.Calls)

      Application.put_env(
        :vxpipe_calls,
        Vxpipe.Calls,
        Keyword.merge(settings,
          provider_credential_repository:
            {ProviderCredentialStore, [repo: Repo, keyring: keyring]},
          admin_repository: {AdminStore, Repo},
          telephony_service_repository: {TelephonyServiceStore, [repo: Repo, keyring: keyring]}
        )
      )

      for {owner, name} <- [
            {:platform, "shared"},
            {tenant.key, "primary"},
            {other.key, "foreign"}
          ] do
        assert {:ok, _} =
                 ProviderCredentials.provision(
                   owner,
                   "google",
                   name,
                   "api_key",
                   %{"api_key" => "private-lookup-sentinel"},
                   []
                 )
      end

      assert {:ok, _} =
               ProviderCredentials.provision(
                 :platform,
                 "telnyx",
                 "telnyx",
                 "api_key",
                 %{
                   "api_key" => "synthetic-carrier-key",
                   "public_key" => Base.encode64(<<1::256>>)
                 },
                 []
               )

      authority = InstallationOperator.authority()

      assert {:ok, _} =
               OperatorTelephonyApplications.create(authority, tenant.key, %{
                 "name" => "office",
                 "provider_connection_id" => "application-one"
               })

      assert {:ok, _} =
               OperatorTelephonyApplications.create(authority, other.key, %{
                 "name" => "foreign",
                 "provider_connection_id" => "application-two"
               })

      response =
        auth
        |> recycle()
        |> https_get("/admin/api/tenants/#{tenant.key}/flow-editor-lookups")

      data = json_response(response, 200)
      assert data["tenant"]["key"] == tenant.key
      assert data["credential_names"]["google"] == ["primary", "shared"]

      assert data["telephony_services"] == [
               %{"key" => "telnyx", "name" => "Telnyx", "provider" => "telnyx"},
               %{"key" => "office", "name" => "office", "provider" => "telnyx"}
             ]

      assert data["mcp_integrations"] == []
      assert data["truncated"] == false
      refute response.resp_body =~ "private-lookup-sentinel"
      refute response.resp_body =~ "api_key"
      refute response.resp_body =~ "application-one"

      previous = Application.get_env(:vxpipe_console, :phone_number_request_options)

      on_exit(fn ->
        if previous,
          do: Application.put_env(:vxpipe_console, :phone_number_request_options, previous),
          else: Application.delete_env(:vxpipe_console, :phone_number_request_options)
      end)

      Req.Test.stub(__MODULE__, fn request ->
        assert request.query_params["filter"]["connection_id"] == "application-one"

        Req.Test.json(request, %{
          "data" => [
            %{
              "id" => "number-one",
              "phone_number" => "+15550001000",
              "connection_id" => "application-one",
              "status" => "active"
            }
          ],
          "meta" => %{"page_number" => 1, "total_pages" => 1}
        })
      end)

      Application.put_env(:vxpipe_console, :phone_number_request_options,
        plug: {Req.Test, __MODULE__}
      )

      source =
        put_in(editor_source(), ["participants", "caller", "connection"], %{
          "service" => "office",
          "mode" => "receive",
          "admission" => "start_call",
          "number" => "+15550001000"
        })

      assert {:ok, stored} = Vxpipe.Calls.save_authorized_flow(authority, tenant.key, source)

      assert {:ok, _} =
               Vxpipe.Calls.publish_authorized_flow(
                 authority,
                 tenant.key,
                 stored.flow_id,
                 stored.revision
               )

      path = "/api/tenants/#{tenant.key}/telephony-services/office/numbers"
      page = auth |> recycle() |> https_get(path) |> json_response(200)
      assert [%{"available" => false, "number" => "+15550001000"}] = page["numbers"]

      page =
        auth
        |> recycle()
        |> https_get(path <> "?flow_id=#{stored.flow_id}")
        |> json_response(200)

      assert [%{"available" => true}] = page["numbers"]
      refute inspect(page) =~ "synthetic-carrier-key"
      refute inspect(page) =~ "application-one"
      anonymous = https_get(path)
      assert json_response(anonymous, 401)["error"]["code"] == "session_required"
      refute response.resp_body =~ "foreign"
      anonymous = https_get("/admin/api/tenants/#{tenant.key}/flow-editor-lookups")
      assert json_response(anonymous, 401)["error"]["code"] == "session_required"
    end

    test "save rejects compiler errors without advancing revisions and storage faults remain value-free",
         %{
           tenant: tenant,
           authenticated: auth
         } do
      path = "/admin/api/tenants/#{tenant.key}/flows"

      source =
        put_in(editor_source(), ["participants", "assistant", "tools"], %{
          "lookup" => %{"type" => "host", "tool" => "unregistered"}
        })

      saved =
        write(auth, :post, path, %{"flow_definition" => editor_source()}) |> json_response(201)

      id = saved["flow"]["flow_id"]

      rejected =
        write(auth, :put, path <> "/#{id}", %{"flow_definition" => source}) |> json_response(422)

      assert rejected["error"]["path"] != []

      assert auth
             |> recycle()
             |> https_get(path <> "/#{id}")
             |> json_response(200)
             |> get_in(["flow", "latest_revision"]) == 1

      settings = Application.fetch_env!(:vxpipe_calls, Vxpipe.Calls)

      Application.put_env(
        :vxpipe_calls,
        Vxpipe.Calls,
        Keyword.put(settings, :flow_repository, {__MODULE__, "private-failure-sentinel"})
      )

      for response <- [
            auth |> recycle() |> https_get(path <> "/#{id}"),
            write(auth, :post, path, %{"flow_definition" => editor_source()})
          ] do
        assert json_response(response, 503) == %{
                 "error" => %{"code" => "flow_authoring_unavailable"}
               }

        refute response.resp_body =~ "private-failure-sentinel"
      end
    end

    test "does not log portable source contents", %{tenant: tenant, authenticated: auth} do
      source =
        put_in(
          editor_source(),
          ["participants", "assistant", "prompt"],
          "private-prompt-sentinel"
        )

      log =
        ExUnit.CaptureLog.capture_log(fn ->
          assert write(auth, :post, "/admin/api/tenants/#{tenant.key}/flows", %{
                   "flow_definition" => source
                 })
                 |> json_response(201)
        end)

      refute log =~ "private-prompt-sentinel"
    end

    test "requires an operator session and CSRF for writes", %{
      tenant: tenant,
      authenticated: auth
    } do
      path = "/admin/api/tenants/#{tenant.key}/flows"

      anonymous =
        post(build_conn(), "https://localhost" <> path, %{"flow_definition" => editor_source()})

      assert json_response(anonymous, 401)["error"]["code"] == "session_required"

      assert_raise Plug.CSRFProtection.InvalidCSRFTokenError, fn ->
        auth
        |> recycle()
        |> then(&%{&1 | private: Map.delete(&1.private, :plug_skip_csrf_protection)})
        |> Plug.Conn.put_req_header("x-csrf-token", "invalid")
        |> post("https://localhost" <> path, %{"flow_definition" => editor_source()})
      end
    end
  end

  defp editor_source do
    %{
      "schema_version" => Vxpipe.CallEngine.Flow.schema_version(),
      "name" => "Editor spec",
      "incoming_call" => %{"caller" => "caller", "handled_by" => "assistant"},
      "defaults" => %{
        "model_type" => "llm",
        "capabilities" => %{
          "model_inference" => %{"provider" => "fixture", "model" => "test"},
          "speech_to_text" => %{"provider" => "morse", "model" => "morse"},
          "text_to_speech" => %{"provider" => "morse", "model" => "morse"}
        }
      },
      "participants" => %{
        "caller" => %{
          "type" => "human",
          "connection" => %{"service" => "web", "mode" => "receive", "admission" => "start_call"}
        },
        "assistant" => %{
          "type" => "agent",
          "prompt" => "Help the caller.",
          "first_message" => %{"mode" => "wait_for_input"},
          "tools" => %{},
          "transfers" => []
        }
      }
    }
  end

  defp write(auth, method, path, body) do
    page = auth |> recycle() |> https_get("/account")
    [_, csrf] = Regex.run(~r/<meta name="csrf-token" content="([^"]+)"/, page.resp_body)
    conn = auth |> recycle() |> Plug.Conn.put_req_header("x-csrf-token", csrf)

    case method do
      :post -> post(conn, "https://localhost" <> path, body)
      :put -> put(conn, "https://localhost" <> path, body)
    end
  end

  defp authenticate do
    post(build_conn(), "https://localhost/auth/api/login", %{
      "email" => FakeUserIdentity.email(),
      "password" => FakeUserIdentity.password()
    })
  end

  defp configure_admin_repository(result) do
    settings = Application.fetch_env!(:vxpipe_calls, Vxpipe.Calls)

    Application.put_env(
      :vxpipe_calls,
      Vxpipe.Calls,
      Keyword.put(settings, :admin_repository, {
        Vxpipe.Console.Test.AdminRepository,
        {self(), result}
      })
    )
  end

  defp https_get(conn \\ build_conn(), path), do: get(conn, "https://localhost#{path}")
end
