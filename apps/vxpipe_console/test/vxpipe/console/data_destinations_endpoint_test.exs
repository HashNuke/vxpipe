defmodule Vxpipe.Console.DataDestinationsEndpointTest do
  use ExUnit.Case, async: false
  import Phoenix.ConnTest
  import Plug.Conn
  alias Vxpipe.Console.Test.{FakeUserIdentity, NavigationIdentity}
  alias Vxpipe.Calls.Administration

  alias Vxpipe.Persistence.{
    AccessKeyStore,
    TenantWebhookKeys,
    CredentialStore,
    DataDestinationStore,
    Repo,
    VariableGrants
  }

  alias Vxpipe.Persistence.Schema.Flow
  alias Vxpipe.Persistence.Schema.Tenant

  @endpoint Vxpipe.Console.Endpoint
  @tenant "DDDDDDDDDDDDDDDD"
  @other "EEEEEEEEEEEEEEEE"
  @base "https://localhost/api/tenants/#{@tenant}/data-destinations"
  @signing "https://localhost/api/tenants/#{@tenant}/webhook-signing-keys"
  @url "https://example.com/crm"
  @fields %{"crm" => ["found", "customer.name"]}
  @create %{"url" => @url}

  setup do
    if is_nil(Process.whereis(Repo)), do: start_supervised!(Repo)
    sandbox = Ecto.Adapters.SQL.Sandbox.start_owner!(Repo, shared: true)
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.stop_owner(sandbox) end)
    store = TenantWebhookKeys.configured(Repo)

    for tenant <- [@tenant, @other] do
      row = Repo.insert!(%Tenant{key: tenant, name: "Request demo"})
      :ok = TenantWebhookKeys.provision(store, row)
    end

    calls = Application.fetch_env!(:vxpipe_calls, Vxpipe.Calls)

    configure(
      :vxpipe_calls,
      Vxpipe.Calls,
      Keyword.merge(calls,
        data_destination_repository: {DataDestinationStore, store},
        access_key_repository: {AccessKeyStore, Repo},
        variable_grant_repository: {VariableGrants, Repo}
      )
    )

    configure(:vxpipe_console, :user_identity_backend, NavigationIdentity)

    auth =
      post(build_conn(), "https://localhost/auth/api/login", %{
        "email" => FakeUserIdentity.email(),
        "password" => FakeUserIdentity.password()
      })

    page = auth |> recycle() |> get("https://localhost/account")
    [_, csrf] = Regex.run(~r/<meta name="csrf-token" content="([^"]+)"/, page.resp_body)
    %{auth: auth, csrf: csrf, store: store}
  end

  test "a tenant operator gets one-time credentials, lists only webhook URLs and IDs, rotates and disables the exact destination",
       c do
    created = send_json(c, :post, @base, @create)
    assert get_resp_header(created, "cache-control") == ["private, no-store"]
    assert get_resp_header(created, "referrer-policy") == ["no-referrer"]
    keys = json_response(created, 201)
    assert Enum.sort(Map.keys(keys)) == ~w(callback_token id public_keys version)
    assert [public] = keys["public_keys"]
    assert String.starts_with?(public, "whpk_")
    {:ok, pin} = DataDestinationStore.authenticate(c.store, keys["callback_token"])
    id = pin.id
    assert keys["id"] == id
    assert keys["version"] == 1
    assert %{"destinations" => [row]} = json_response(get(recycle(c.auth), @base), 200)
    assert row == %{"id" => id, "url" => @url}
    assert send_json(c, :post, @base, @create).status == 409
    path = @base <> "/" <> id

    assert send_json(c, :post, String.replace(path, @tenant, @other) <> "/rotate", %{}).status ==
             404

    rotated = json_response(send_json(c, :post, path <> "/rotate", %{}), 200)

    assert {:error, :unauthorized} =
             DataDestinationStore.authenticate(c.store, keys["callback_token"])

    assert {:ok, ^pin} = DataDestinationStore.authenticate(c.store, rotated["callback_token"])
    assert rotated["public_keys"] == [public]
    assert rotated["version"] == 1
    refute Map.has_key?(rotated, "signing_key")
    assert send_json(c, :delete, path, %{}).status == 204
    assert send_json(c, :delete, path, %{}).status == 204

    assert {:error, :unauthorized} =
             DataDestinationStore.authenticate(c.store, rotated["callback_token"])

    assert %{"destinations" => []} = json_response(get(recycle(c.auth), @base), 200)
  end

  test "tenant public verification keys exist independently and rotation is versioned", c do
    assert %{"version" => 1, "public_keys" => [first]} =
             initial = json_response(get(recycle(c.auth), @signing), 200)

    assert Enum.sort(Map.keys(initial)) == ~w(public_keys version)
    assert String.starts_with?(first, "whpk_")

    for invalid <- [%{}, %{version: 0}, %{version: "1"}, %{version: 1, key: "chosen"}] do
      assert send_json(c, :post, @signing <> "/rotate", invalid).status == 422
    end

    created = json_response(send_json(c, :post, @base, @create), 201)
    assert created["public_keys"] == [first]
    rotated = json_response(send_json(c, :post, @signing <> "/rotate", %{version: 1}), 200)
    assert Enum.sort(Map.keys(rotated)) == ~w(public_keys version)
    assert %{"version" => 2, "public_keys" => [second, ^first]} = rotated
    assert send_json(c, :post, @signing <> "/rotate", %{version: 1}).status == 409
    assert json_response(get(recycle(c.auth), @signing), 200) == rotated

    assert %{"version" => 3, "public_keys" => [^second]} =
             json_response(
               send_json(c, :post, @signing <> "/retire-previous", %{version: 2}),
               200
             )

    assert {:ok, _} = DataDestinationStore.authenticate(c.store, created["callback_token"])
  end

  test "destination operations require a CSRF-protected session with tenant service write permission",
       c do
    assert json_response(get(build_conn(), @base), 401)["error"]["code"] == "session_required"
    explicit = recycle(c.auth) |> put_req_header("authorization", "Bearer invalid") |> get(@base)
    assert explicit.status == 401

    assert_raise Plug.CSRFProtection.InvalidCSRFTokenError, fn ->
      c.auth
      |> recycle()
      |> then(&%{&1 | private: Map.delete(&1.private, :plug_skip_csrf_protection)})
      |> post(@base, @create)
    end

    principal = FakeUserIdentity.principal()
    grants = MapSet.delete(principal.grants, "tenant_services.write")
    configure(:vxpipe_console, :navigation_test_principal, {:ok, %{principal | grants: grants}})
    assert get(recycle(c.auth), @signing).status == 403
    assert send_json(c, :post, @signing <> "/rotate", %{version: 1}).status == 403
    assert get(recycle(c.auth), @base).status == 403
    assert send_json(c, :post, @base, @create).status == 403
    assert DataDestinationStore.list(c.store, @tenant) == []
  end

  test "only a plain HTTPS URL may be supplied, never a caller-selected write scope", c do
    for invalid <- [
          %{},
          Map.put(@create, "tenant_key", @other),
          Map.put(@create, "token", "invalid"),
          %{@create | "url" => "http://example.org"},
          Map.put(@create, "fields", @fields),
          Map.put(@create, "fields", %{})
        ] do
      assert send_json(c, :post, @base, invalid).status == 422
    end

    assert send_json(c, :post, @base <> "?foo=bar", @create).status == 422
    assert DataDestinationStore.list(c.store, @tenant) == []
  end

  test "authorized key operators review, replace and revoke silent variable writes for one flow",
       c do
    {key, flow, base} = calls_scope()
    path = base <> "/" <> flow
    list = get(recycle(c.auth), base)
    assert get_resp_header(list, "cache-control") == ["private, no-store"]
    assert json_response(list, 200) == %{"grants" => []}

    assert [row] =
             json_response(
               get(
                 recycle(c.auth),
                 "https://localhost/api/api-keys?q=GrantsFixtureDDDDDDDDDDDDDDDD"
               ),
               200
             )["keys"]

    assert row["id"] == key
    assert row["can_manage_variables"] == true
    assert send_json(c, :put, path, %{"fields" => @fields}).status == 204
    assert {:ok, @fields} = VariableGrants.fetch(Repo, @tenant, key, flow)

    assert json_response(get(recycle(c.auth), base), 200) ==
             %{"grants" => [%{"flow_id" => flow, "fields" => @fields}]}

    for invalid <- [
          %{},
          %{"fields" => nil},
          %{"fields" => %{"a" => []}},
          %{"fields" => @fields, "live" => true}
        ] do
      assert send_json(c, :put, path, invalid).status == 422
    end

    assert send_json(c, :put, path <> "?live=1", %{"fields" => %{}}).status == 422

    assert send_json(c, :put, String.replace(path, @tenant, @other), %{"fields" => %{}}).status ==
             403

    assert {:ok, @fields} = VariableGrants.fetch(Repo, @tenant, key, flow)
    assert send_json(c, :put, path, %{"fields" => %{}}).status == 204
    assert {:error, :forbidden} = VariableGrants.fetch(Repo, @tenant, key, flow)
    assert json_response(get(recycle(c.auth), base), 200) == %{"grants" => []}
  end

  test "ordinary API-key field permissions require calls and access-key delegation", c do
    {key, flow, base} = calls_scope()
    assert get(build_conn(), base).status == 401

    assert get(recycle(c.auth) |> put_req_header("authorization", "Bearer invalid"), base).status ==
             401

    principal = FakeUserIdentity.principal()

    for excluded <- ~w(access_keys.write calls.write) do
      grants = MapSet.delete(principal.grants, excluded)
      configure(:vxpipe_console, :navigation_test_principal, {:ok, %{principal | grants: grants}})
      assert get(recycle(c.auth), base).status == 403
      assert send_json(c, :put, base <> "/" <> flow, %{"fields" => @fields}).status == 403

      assert [row] =
               json_response(
                 get(
                   recycle(c.auth),
                   "https://localhost/api/api-keys?q=GrantsFixtureDDDDDDDDDDDDDDDD"
                 ),
                 200
               )["keys"]

      assert row["can_manage_variables"] == false
      assert {:error, :forbidden} = VariableGrants.fetch(Repo, @tenant, key, flow)
    end
  end

  defp calls_scope do
    options = [credential_repository: {CredentialStore, Repo}]

    {:ok, key} =
      Administration.issue_api_key(@tenant, "GrantsFixtureDDDDDDDDDDDDDDDD", [:calls], options)

    flow = Repo.insert!(%Flow{tenant_id: Repo.get_by!(Tenant, key: @tenant).id})

    {key.id, Integer.to_string(flow.id),
     "https://localhost/api/tenants/#{@tenant}/api-keys/#{key.id}/variable-grants"}
  end

  defp send_json(c, method, url, body) do
    conn =
      c.auth
      |> recycle()
      |> put_req_header("x-csrf-token", c.csrf)
      |> put_req_header("content-type", "application/json")

    dispatch(conn, @endpoint, method, url, JSON.encode!(body))
  end

  defp configure(app, key, value) do
    old = Application.fetch_env(app, key)
    Application.put_env(app, key, value)

    on_exit(fn ->
      case old do
        {:ok, previous} -> Application.put_env(app, key, previous)
        :error -> Application.delete_env(app, key)
      end
    end)
  end
end
