defmodule Vxpipe.Console.AdminOnboardingEndpointTest do
  use ExUnit.Case, async: false

  import Phoenix.ConnTest
  import Plug.Conn, only: [put_req_header: 3]

  alias Vxpipe.Calls.Tenant
  alias Vxpipe.Console.Test.{FakeUserIdentity, NavigationIdentity}

  @endpoint Vxpipe.Console.Endpoint

  setup do
    original_calls = Application.fetch_env!(:vxpipe_calls, Vxpipe.Calls)
    original_backend = Application.get_env(:vxpipe_console, :user_identity_backend)

    on_exit(fn ->
      Application.put_env(:vxpipe_calls, Vxpipe.Calls, original_calls)
      Application.delete_env(:vxpipe_console, :navigation_test_principal)

      if original_backend,
        do: Application.put_env(:vxpipe_console, :user_identity_backend, original_backend),
        else: Application.delete_env(:vxpipe_console, :user_identity_backend)
    end)

    Application.put_env(:vxpipe_console, :user_identity_backend, FakeUserIdentity)
    :ok
  end

  for prefix <- ["/api", "/admin/api"] do
    @ensure_path prefix <> "/onboarding/demo-tenant"
    test "creates or resumes DemoTenant through #{prefix} with browser authority" do
      tenant = %Tenant{
        key: "DEMOabcdefgh1234",
        name: "DemoTenant",
        inserted_at: ~U[2026-09-18 05:00:00Z]
      }

      configure_demo_repository({:ok, tenant})
      authenticated = authenticate()
      csrf = admin_csrf(authenticated)

      response =
        authenticated
        |> recycle()
        |> put_req_header("x-csrf-token", csrf)
        |> post("https://localhost" <> @ensure_path)

      assert json_response(response, 200) == %{
               "tenant" => %{
                 "key" => tenant.key,
                 "name" => "DemoTenant",
                 "created_at" => "2026-09-18T05:00:00Z"
               }
             }

      assert_received {:demo_tenant_requested, %Tenant{name: "Demo"}}
    end

    test "#{prefix} rejects missing authority or CSRF and reports unavailable storage" do
      configure_demo_repository({:error, :repository_unavailable})

      anonymous = post(build_conn(), "https://localhost" <> @ensure_path)
      assert json_response(anonymous, 401)["error"]["code"] == "session_required"

      authenticated = authenticate()

      assert_raise Plug.CSRFProtection.InvalidCSRFTokenError, fn ->
        authenticated
        |> recycle()
        |> then(&%{&1 | private: Map.delete(&1.private, :plug_skip_csrf_protection)})
        |> put_req_header("x-csrf-token", "invalid")
        |> post("https://localhost" <> @ensure_path)
      end

      refute_received {:demo_tenant_requested, _candidate}

      csrf = admin_csrf(authenticated)

      unavailable =
        authenticated
        |> recycle()
        |> put_req_header("x-csrf-token", csrf)
        |> post("https://localhost" <> @ensure_path)

      assert json_response(unavailable, 503) == %{
               "error" => %{"code" => "demo_tenant_unavailable"}
             }
    end
  end

  test "only an installation tenant manager can complete onboarding for the bound demo" do
    key = "DEMOabcdefgh1234"
    path = "/api/onboarding/demo-tenant/complete"
    configure_demo_repository(:ok)
    conn = authenticate()
    csrf = admin_csrf(conn)

    submit = fn ->
      conn
      |> recycle()
      |> put_req_header("x-csrf-token", csrf)
      |> post("https://localhost" <> path, %{"tenant_key" => key})
    end

    assert response(submit.(), 204) == ""
    assert_received {:complete_demo, ^key}
    Application.put_env(:vxpipe_console, :user_identity_backend, NavigationIdentity)
    put_member([], %{})
    assert submit.().status == 403
    refute_received {:complete_demo, _}
  end

  test "demo ensure rejects explicit Authorization and insufficient actual actor grants" do
    authenticated = authenticate()

    for path <- ["/api/onboarding/demo-tenant", "/admin/api/onboarding/demo-tenant"] do
      assert authenticated
             |> recycle()
             |> put_req_header("authorization", "Bearer synthetic-key")
             |> put_req_header("content-type", "application/json")
             |> post(path, "not-json")
             |> json_response(401) == %{"error" => %{"code" => "session_required"}}
    end

    Application.put_env(:vxpipe_console, :user_identity_backend, NavigationIdentity)
    put_member([], %{})

    for path <- ["/api/onboarding/demo-tenant", "/admin/api/onboarding/demo-tenant"] do
      assert authenticated |> recycle() |> post(path) |> json_response(403)
      assert build_conn() |> post("http://public.example" <> path) |> response(404)
    end

    refute_received {:demo_tenant_requested, _}
  end

  test "keeps sample installation blocked until speech and model credentials exist" do
    tenant = %Tenant{
      key: "DEMOabcdefgh1234",
      name: "DemoTenant",
      inserted_at: ~U[2026-09-18 05:00:00Z]
    }

    put_calls_repository(
      :provider_credential_repository,
      {Vxpipe.Console.Test.OperatorCredentialRepository,
       {self(), {:ok, %{tenant: %{key: tenant.key, name: tenant.name}, bindings: []}}}}
    )

    configure_demo_repository({:ok, tenant})

    authenticated = authenticate()
    csrf = admin_csrf(authenticated)

    response =
      authenticated
      |> recycle()
      |> put_req_header("x-csrf-token", csrf)
      |> post("https://localhost/admin/api/onboarding/demo-tenant/samples", %{
        tenant_key: "DEMOabcdefgh1234"
      })

    assert json_response(response, 422) == %{
             "error" => %{"code" => "sample_prerequisites_missing"}
           }
  end

  test "sample installation requires flow write access to the demo tenant" do
    tenant = %Tenant{
      key: "DEMOabcdefgh1234",
      name: "DemoTenant",
      inserted_at: ~U[2026-09-18 05:00:00Z]
    }

    put_calls_repository(
      :provider_credential_repository,
      {Vxpipe.Console.Test.OperatorCredentialRepository,
       {self(), {:ok, %{tenant: %{key: tenant.key, name: tenant.name}, bindings: []}}}}
    )

    configure_demo_repository({:ok, tenant})
    Application.put_env(:vxpipe_console, :user_identity_backend, NavigationIdentity)

    put_member(["tenants.write"], %{})
    assert json_response(install_samples(), 403) == %{"error" => %{"code" => "forbidden"}}

    put_member(["tenants.write", "flows.read", "flows.write"], %{
      tenant.key => :read_write
    })

    assert json_response(install_samples(), 422) == %{
             "error" => %{"code" => "sample_prerequisites_missing"}
           }
  end

  test "sample aliases require sessions and an explicit existing demo tenant" do
    tenant = %Tenant{key: "DEMOabcdefgh1234", name: "Demo", inserted_at: ~U[2026-09-18 05:00:00Z]}
    configure_demo_repository({:ok, tenant})

    put_calls_repository(
      :provider_credential_repository,
      {Vxpipe.Console.Test.OperatorCredentialRepository,
       {self(), {:ok, %{tenant: %{key: tenant.key, name: tenant.name}, bindings: []}}}}
    )

    authenticated = authenticate()

    for path <- [
          "/api/onboarding/demo-tenant/samples",
          "/admin/api/onboarding/demo-tenant/samples"
        ] do
      assert build_conn() |> post("http://public.example" <> path) |> response(404)
      path = "https://localhost" <> path

      assert_raise Plug.CSRFProtection.InvalidCSRFTokenError, fn ->
        authenticated
        |> recycle()
        |> then(&%{&1 | private: Map.delete(&1.private, :plug_skip_csrf_protection)})
        |> put_req_header("x-csrf-token", "invalid")
        |> post(path, %{tenant_key: tenant.key})
      end

      assert build_conn() |> post(path, %{tenant_key: tenant.key}) |> json_response(401)

      assert authenticated
             |> recycle()
             |> put_req_header("authorization", "Bearer synthetic-key")
             |> put_req_header("content-type", "application/json")
             |> post(path, "not-json")
             |> json_response(401) == %{"error" => %{"code" => "session_required"}}

      assert authenticated |> recycle() |> post(path, %{}) |> json_response(422) ==
               %{"error" => %{"code" => "invalid_tenant_key"}}

      assert authenticated
             |> recycle()
             |> post(path, %{tenant_key: "OTHERabcdefgh123"})
             |> json_response(404) ==
               %{"error" => %{"code" => "demo_tenant_not_found"}}

      assert authenticated
             |> recycle()
             |> post(path, %{tenant_key: tenant.key})
             |> json_response(422) ==
               %{"error" => %{"code" => "sample_prerequisites_missing"}}
    end

    refute_received {:demo_tenant_requested, _}
  end

  defp put_member(grants, assignments) do
    principal = %{
      FakeUserIdentity.principal()
      | account_kind: :member,
        grants: MapSet.new(grants),
        assigned_tenants: assignments,
        all_tenant_actions: MapSet.new()
    }

    Application.put_env(:vxpipe_console, :navigation_test_principal, {:ok, principal})
  end

  defp install_samples do
    authenticated = authenticate()

    authenticated
    |> recycle()
    |> put_req_header("x-csrf-token", admin_csrf(authenticated))
    |> post("https://localhost/admin/api/onboarding/demo-tenant/samples", %{
      tenant_key: "DEMOabcdefgh1234"
    })
  end

  defp authenticate do
    post(build_conn(), "https://localhost/auth/api/login", %{
      "email" => FakeUserIdentity.email(),
      "password" => FakeUserIdentity.password()
    })
  end

  defp admin_csrf(authenticated) do
    page = authenticated |> recycle() |> https_get("/account")
    [_, token] = Regex.run(~r/<meta name="csrf-token" content="([^"]+)"/, page.resp_body)
    token
  end

  defp configure_demo_repository(result) do
    put_calls_repository(
      :demo_tenant_repository,
      {Vxpipe.Console.Test.DemoTenantRepository, {self(), result}}
    )
  end

  defp put_calls_repository(key, repository) do
    settings = Application.fetch_env!(:vxpipe_calls, Vxpipe.Calls)
    Application.put_env(:vxpipe_calls, Vxpipe.Calls, Keyword.put(settings, key, repository))
  end

  defp https_get(conn, path), do: get(conn, "https://localhost#{path}")
end
