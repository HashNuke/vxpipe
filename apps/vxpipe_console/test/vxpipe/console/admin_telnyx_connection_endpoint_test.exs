defmodule Vxpipe.Console.AdminTelnyxConnectionEndpointTest do
  use ExUnit.Case, async: false
  import Phoenix.ConnTest
  import Plug.Conn, only: [put_req_header: 3]

  alias Vxpipe.Calls.{Administration, ProviderCredentials, TelephonyServices}
  alias Vxpipe.Console.Test.FakeUserIdentity

  alias Vxpipe.Persistence.{
    AdminStore,
    CredentialKeyring,
    CredentialStore,
    ProviderCredentialStore,
    Repo,
    TelephonyServiceStore
  }

  @endpoint Vxpipe.Console.Endpoint

  setup do
    if is_nil(Process.whereis(Repo)), do: start_supervised!(Repo)
    owner = Ecto.Adapters.SQL.Sandbox.start_owner!(Repo, shared: true)
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.stop_owner(owner) end)
    original = Application.fetch_env!(:vxpipe_calls, Vxpipe.Calls)
    original_backend = Application.get_env(:vxpipe_console, :user_identity_backend)

    on_exit(fn ->
      Application.put_env(:vxpipe_calls, Vxpipe.Calls, original)

      if original_backend,
        do: Application.put_env(:vxpipe_console, :user_identity_backend, original_backend),
        else: Application.delete_env(:vxpipe_console, :user_identity_backend)
    end)

    {:ok, keyring} = CredentialKeyring.new("api", %{"api" => :crypto.strong_rand_bytes(32)})
    context = [repo: Repo, keyring: keyring]

    options = [
      credential_repository: {CredentialStore, Repo},
      provider_credential_repository: {ProviderCredentialStore, context},
      telephony_service_repository: {TelephonyServiceStore, context},
      flow_repository: {Vxpipe.Persistence.FlowStore, Repo},
      registries: %{host_tools: %{}},
      admin_repository: {AdminStore, Repo}
    ]

    Application.put_env(:vxpipe_calls, Vxpipe.Calls, Keyword.merge(original, options))
    Application.put_env(:vxpipe_console, :user_identity_backend, FakeUserIdentity)

    {:ok, tenant, issued} = Administration.bootstrap_tenant("API phone tenant", [:admin], options)
    {:ok, other, _} = Administration.bootstrap_tenant("Other API tenant", [:admin], options)

    {:ok, credential} =
      ProviderCredentials.provision(
        :platform,
        "telnyx",
        "telnyx",
        "api_key",
        %{
          "api_key" => "synthetic-http-application-secret",
          "public_key" => Base.encode64(<<1::256>>)
        },
        options
      )

    %{
      tenant: tenant,
      other: other,
      issued: issued,
      credential: credential,
      options: options,
      path: "/api/tenants/#{tenant.key}/telnyx-connection"
    }
  end

  test "platform and tenant settings save and reopen with no credential payload", data do
    auth = authenticate()
    token = csrf(auth)

    platform =
      write(
        auth,
        :patch,
        "/api/platform/telnyx-connection",
        %{"application_id" => "shared-application"},
        token
      )

    assert %{"platform_application_id" => "shared-application", "applications" => []} =
             json_response(platform, 200)

    refute platform.resp_body =~ "synthetic-http-application-secret"

    saved = write(auth, :patch, data.path, %{"application_id" => nil}, token)

    assert %{
             "applications" => [
               %{
                 "id" => id,
                 "provider_connection_id" => nil,
                 "effective_application_id" => "shared-application",
                 "source" => "platform"
               }
             ],
             "webhook_urls" => %{"platform" => platform_url, "tenant" => tenant_url}
           } = json_response(saved, 200)

    assert json_response(saved, 200)["tenant"] == %{
             "key" => data.tenant.key,
             "name" => data.tenant.name
           }

    assert platform_url =~ "/webhooks/platform/telnyx"
    assert tenant_url =~ data.tenant.key

    assert json_response(get(recycle(auth), "https://localhost#{data.path}"), 200) ==
             json_response(saved, 200)

    updated =
      write(
        auth,
        :patch,
        data.path,
        %{
          "service_id" => id,
          "application_id" => "tenant-app",
          "credentials" => %{
            "api_key" => "tenant-http-private",
            "public_key" => Base.encode64(<<1::256>>)
          }
        },
        token
      )

    assert %{"credential" => %{"source" => "tenant"}, "applications" => [%{"source" => "tenant"}]} =
             json_response(updated, 200)

    refute updated.resp_body =~ "tenant-http-private"
    refute updated.resp_body =~ Base.encode64(<<1::256>>)

    reset = write(auth, :patch, data.path, %{"credentials" => nil}, token)

    assert %{
             "credential" => %{"source" => "platform"},
             "applications" => [%{"provider_connection_id" => "tenant-app"}]
           } = json_response(reset, 200)
  end

  test "HTTP save failures leave previous settings intact", data do
    auth = authenticate()
    token = csrf(auth)
    initial = write(auth, :patch, data.path, %{"application_id" => "original"}, token)
    assert initial.status == 200

    failed =
      write(
        auth,
        :patch,
        data.path,
        %{
          "service_id" => Vxpipe.Calls.PublicId.uuid(),
          "application_id" => "bad-target",
          "credentials" => %{
            "api_key" => "rolled-back-private",
            "public_key" => Base.encode64(<<1::256>>)
          }
        },
        token
      )

    assert json_response(failed, 404) == %{"error" => %{"code" => "telephony_service_not_found"}}
    assert {:ok, []} = ProviderCredentials.list(data.tenant.key, data.options)
    assert {:ok, current} = TelephonyServices.fetch(data.tenant.key, "telnyx", data.options)
    assert current.provider_connection_id == "original"

    invalid =
      write(
        auth,
        :patch,
        data.path,
        %{"application_id" => "original", "credentials" => %{"public_key" => "not-a-key"}},
        token
      )

    assert json_response(invalid, 422) == %{"error" => %{"code" => "invalid_provider_auth"}}
  end

  test "connection reads and writes require a session and writes require CSRF", data do
    assert build_conn() |> get("https://localhost#{data.path}") |> response(401)
    auth = authenticate()

    assert_raise Plug.CSRFProtection.InvalidCSRFTokenError, fn ->
      write(auth, :patch, data.path, %{"application_id" => "own"}, nil)
    end

    forbidden =
      build_conn()
      |> put_req_header("authorization", "Bearer #{data.issued.secret}")
      |> get("https://localhost#{data.path}")

    assert forbidden.status == 401
  end

  test "tenant SIP settings verify encrypted carrier logins and project only matching choices",
       data do
    auth = authenticate()
    token = csrf(auth)
    login = %{"username" => "demoSupport", "password" => "fixture-password"}
    save = fn attrs -> write(auth, :patch, data.path, %{"sip_credentials" => attrs}, token) end
    assert save.(login).status == 422

    assert write(
             auth,
             :patch,
             "/api/platform/telnyx-connection",
             %{"sip_credentials" => login},
             token
           ).status == 422

    provision(data, auth, token)
    mock_telnyx()
    assert save.(Map.put(login, "extra", true)).status == 422
    assert save.(%{login | "password" => "another-password"}).status == 422
    assert save.(%{login | "username" => "clearText"}).status == 422
    saved = save.(login)

    assert %{"sip_credentials" => [%{"id" => id, "username" => "demoSupport", "flows" => 0}]} =
             json_response(saved, 200)

    refute saved.resp_body =~ "fixture-password"
    assert save.(login).status == 409
    assert save.(Map.put(login, "id", id)).status == 200

    lookups =
      get(
        recycle(auth),
        "https://localhost/admin/api/tenants/#{data.tenant.key}/flow-editor-lookups"
      )

    assert [
             %{
               "key" => "telnyx",
               "sip_credentials" => [
                 %{"id" => ^id, "service" => "support", "username" => "demoSupport"}
               ]
             }
           ] = json_response(lookups, 200)["telephony_services"]

    refute lookups.resp_body =~ "fixture-password"
    assert %{"sip_credentials" => []} = json_response(save.(%{"id" => id, "remove" => true}), 200)
    assert save.(Map.put(login, "id", id)).status == 409
    assert [%{"id" => replacement}] = json_response(save.(login), 200)["sip_credentials"]
    refute replacement == id
  end

  test "an unreadable login is removable and does not disable other Flows or Telnyx settings",
       data do
    auth = authenticate()
    token = csrf(auth)
    provision(data, auth, token)

    {:ok, id} =
      Vxpipe.Calls.SIPCredentials.put(
        data.tenant.key,
        "support",
        "demoSupport",
        "fixture-password",
        data.options
      )

    {:ok, other} =
      Vxpipe.Calls.SIPCredentials.put(
        data.tenant.key,
        "sales",
        "demoSales",
        "sales-password",
        data.options
      )

    row = Repo.get_by!(Vxpipe.Persistence.Schema.TelephonyService, sip_credential_id: id)
    Repo.update!(Ecto.Changeset.change(row, sip_ciphertext: <<0::256>>), log: false)
    settings = get(recycle(auth), "https://localhost#{data.path}") |> json_response(200)

    assert %{"id" => ^id, "username" => nil} =
             Enum.find(settings["sip_credentials"], &(&1["id"] == id))

    lookups =
      get(
        recycle(auth),
        "https://localhost/admin/api/tenants/#{data.tenant.key}/flow-editor-lookups"
      )

    assert [%{"sip_credentials" => [%{"id" => ^other}]}] =
             json_response(lookups, 200)["telephony_services"]

    assert write(
             auth,
             :patch,
             data.path,
             %{"sip_credentials" => %{"id" => id, "remove" => true}},
             token
           ).status == 200
  end

  test "Flow HTTP writes validate SIP JSON and guard logins in active revisions", data do
    auth = authenticate()
    token = csrf(auth)
    provision(data, auth, token)
    mount = @endpoint.config(:gateway_mount)
    on_exit(fn -> Phoenix.Config.put(@endpoint, :gateway_mount, mount) end)
    api = [enabled: true, browser_auth: {Vxpipe.Console.ProductAPIAuthentication, []}]

    Phoenix.Config.put(
      @endpoint,
      :gateway_mount,
      Vxpipe.Gateway.HTTP.Mount.init(flow_reads: api, flow_authoring: api)
    )

    {:ok, id} =
      Vxpipe.Calls.SIPCredentials.put(
        data.tenant.key,
        "support",
        "demoSupport",
        "fixture-password",
        data.options
      )

    {:ok, other} =
      Vxpipe.Calls.SIPCredentials.put(
        data.tenant.key,
        "sales",
        "demoSales",
        "sales-password",
        data.options
      )

    path = "/api/tenants/#{data.tenant.key}/flows"

    flow =
      put_in(source(), [:participants, "caller", :connection, :sip_credential_id], id)
      |> Jason.encode!()
      |> Jason.decode!()

    saved = write(auth, :post, path, %{"flow_definition" => flow}, token) |> json_response(201)
    url = path <> "/#{saved["flow"]["flow_id"]}"

    for changes <- [
          %{"service" => "telnyx"},
          %{"sip_credential_id" => other},
          %{"sip_credential_id" => nil},
          %{"connection_type" => "call_control"},
          %{"password" => "must-never-persist"},
          %{"sip_credential_id" => %{"username" => "foo"}}
        ] do
      invalid = update_in(flow, ["participants", "caller", "connection"], &Map.merge(&1, changes))

      for {method, uri} <- [{:post, path}, {:put, url}] do
        rejected = write(auth, method, uri, %{"flow_definition" => invalid}, token)
        assert rejected.status == 422, inspect({method, changes, rejected.status})
        refute rejected.resp_body =~ "must-never-persist"
      end
    end

    assert write(auth, :post, url <> "/revisions/1/publish", %{}, token).status == 200
    settings = get(recycle(auth), "https://localhost#{data.path}") |> json_response(200)
    assert [%{"flows" => 0}, %{"flows" => 1, "id" => ^id}] = settings["sip_credentials"]

    assert write(
             auth,
             :patch,
             data.path,
             %{"sip_credentials" => %{"id" => id, "remove" => true}},
             token
           ).status == 409
  end

  defp provision(data, auth, token) do
    key = Base.encode64(<<1::256>>)

    assert write(
             auth,
             :patch,
             data.path,
             %{
               "application_id" => "tenant-app",
               "credentials" => %{"api_key" => "tenant-http-private", "public_key" => key}
             },
             token
           ).status == 200

    {:ok, [credential]} = ProviderCredentials.list(data.tenant.key, data.options)

    for {name, trunk} <- [{"support", "111"}, {"sales", "222"}] do
      assert {:ok, _} =
               TelephonyServices.register(
                 data.tenant.key,
                 %{
                   "name" => name,
                   "ingress_key" => "phone-#{data.tenant.key}-#{name}",
                   "provider" => "telnyx",
                   "connection_type" => "sip",
                   "provider_connection_id" => trunk,
                   "credential_id" => credential.id,
                   "public_key" => key,
                   "outbound_number" => "+15550001000"
                 },
                 data.options
               )
    end
  end

  defp mock_telnyx do
    original = Application.get_env(:vxpipe_console, :phone_number_request_options, [])

    on_exit(fn ->
      Application.put_env(:vxpipe_console, :phone_number_request_options, original)
    end)

    Application.put_env(:vxpipe_console, :phone_number_request_options,
      plug: {Req.Test, __MODULE__}
    )

    Req.Test.stub(__MODULE__, fn conn ->
      assert conn.request_path == "/v2/credential_connections"
      assert conn.method == "GET"
      assert Plug.Conn.get_req_header(conn, "authorization") == ["Bearer tenant-http-private"]

      Req.Test.json(conn, %{
        data: [
          %{
            id: "111",
            active: true,
            user_name: "demoSupport",
            password: "fixture-password",
            encrypted_media: "SRTP"
          },
          %{
            id: "222",
            active: true,
            user_name: "clearText",
            password: "fixture-password",
            encrypted_media: nil
          }
        ],
        meta: %{total_pages: 1}
      })
    end)
  end

  defp source do
    %{
      schema_version: "20261128.01",
      name: "Scoped phone caller",
      incoming_call: %{caller: "caller", handled_by: "assistant"},
      wait_sounds: nil,
      defaults: %{
        model_type: "llm",
        capabilities: %{
          speech_to_text: %{provider: "morse", model: "morse"},
          model_inference: %{provider: "fixture", model: "local"},
          text_to_speech: %{provider: "morse", model: "morse"}
        }
      },
      participants: %{
        "caller" => %{
          type: "human",
          connection: %{
            service: "support",
            mode: "receive",
            number: "+15550001000",
            admission: "start_call"
          }
        },
        "assistant" => %{
          type: "agent",
          prompt: "Help the caller.",
          tools: %{},
          first_message: %{mode: "wait_for_input"}
        }
      }
    }
  end

  defp authenticate do
    post(build_conn(), "https://localhost/auth/api/login", %{
      "email" => FakeUserIdentity.email(),
      "password" => FakeUserIdentity.password()
    })
    |> recycle()
    |> get("https://localhost/account")
  end

  defp csrf(authenticated) do
    [_, token] = Regex.run(~r/<meta name="csrf-token" content="([^"]+)"/, authenticated.resp_body)
    token
  end

  defp write(authenticated, method, path, body, token) do
    conn =
      authenticated
      |> recycle()
      |> then(&%{&1 | private: Map.delete(&1.private, :plug_skip_csrf_protection)})

    conn = if token, do: put_req_header(conn, "x-csrf-token", token), else: conn

    case method do
      :put -> put(conn, "https://localhost#{path}", body)
      :post -> post(conn, "https://localhost#{path}", body)
      :patch -> patch(conn, "https://localhost#{path}", body)
    end
  end
end
