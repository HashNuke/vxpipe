defmodule Vxpipe.Console.DataDestinationsEndpointTest do
  use ExUnit.Case, async: false
  import Phoenix.ConnTest
  import Plug.Conn
  alias Vxpipe.Console.Test.{FakeUserIdentity, NavigationIdentity}
  alias Vxpipe.Persistence.{CredentialKeyring, DataDestinationStore, Repo}
  alias Vxpipe.Persistence.Schema.Tenant

  @endpoint Vxpipe.Console.Endpoint
  @tenant "DDDDDDDDDDDDDDDD"
  @other "EEEEEEEEEEEEEEEE"
  @base "https://localhost/api/tenants/#{@tenant}/data-destinations"
  @url "https://example.com/crm"
  @fields %{"crm" => ["found", "customer.name"]}
  @create %{"url" => @url, "fields" => @fields}

  setup do
    if is_nil(Process.whereis(Repo)), do: start_supervised!(Repo)
    sandbox = Ecto.Adapters.SQL.Sandbox.start_owner!(Repo, shared: true)
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.stop_owner(sandbox) end)
    for tenant <- [@tenant, @other], do: Repo.insert!(%Tenant{key: tenant, name: "Request demo"})
    {:ok, ring} = CredentialKeyring.new("local", %{"local" => :crypto.strong_rand_bytes(32)})
    store = [repo: Repo, keyring: ring]
    calls = Application.fetch_env!(:vxpipe_calls, Vxpipe.Calls)

    configure(
      :vxpipe_calls,
      Vxpipe.Calls,
      Keyword.put(calls, :data_destination_repository, {DataDestinationStore, store})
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

  test "a tenant operator gets one-time credentials, lists only scopes, rotates and disables the exact destination",
       c do
    created = send_json(c, :post, @base, @create)
    assert get_resp_header(created, "cache-control") == ["private, no-store"]
    assert get_resp_header(created, "referrer-policy") == ["no-referrer"]
    keys = json_response(created, 201)
    assert Enum.sort(Map.keys(keys)) == ~w(callback_token signing_key)
    assert String.starts_with?(keys["signing_key"], "whsec_")
    {:ok, pin} = DataDestinationStore.authenticate(c.store, keys["callback_token"])
    id = pin.id
    assert {:ok, [signing]} = DataDestinationStore.signing_keys(c.store, pin)
    assert signing == keys["signing_key"]
    assert %{"destinations" => [row]} = json_response(get(recycle(c.auth), @base), 200)
    assert row == %{"id" => id, "url" => @url, "fields" => @fields}
    assert send_json(c, :post, @base, @create).status == 409
    path = @base <> "/" <> id

    assert send_json(c, :post, String.replace(path, @tenant, @other) <> "/rotate", %{}).status ==
             404

    rotated = json_response(send_json(c, :post, path <> "/rotate", %{}), 200)

    assert {:error, :unauthorized} =
             DataDestinationStore.authenticate(c.store, keys["callback_token"])

    assert {:ok, ^pin} = DataDestinationStore.authenticate(c.store, rotated["callback_token"])
    assert {:ok, [fresh, ^signing]} = DataDestinationStore.signing_keys(c.store, pin)
    assert fresh == rotated["signing_key"]
    assert send_json(c, :post, path <> "/retire-previous", %{}).status == 204
    assert {:ok, [^fresh]} = DataDestinationStore.signing_keys(c.store, pin)
    assert send_json(c, :delete, path, %{}).status == 204
    assert send_json(c, :delete, path, %{}).status == 204

    assert {:error, :unauthorized} =
             DataDestinationStore.authenticate(c.store, rotated["callback_token"])

    assert %{"destinations" => []} = json_response(get(recycle(c.auth), @base), 200)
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
    assert get(recycle(c.auth), @base).status == 403
    assert send_json(c, :post, @base, @create).status == 403
    assert DataDestinationStore.list(c.store, @tenant) == []
  end

  test "only an HTTPS endpoint and explicit field scope may be supplied", c do
    for invalid <- [
          %{},
          Map.put(@create, "tenant_key", @other),
          Map.put(@create, "token", "invalid"),
          %{@create | "url" => "http://example.org"},
          %{@create | "fields" => %{}}
        ] do
      assert send_json(c, :post, @base, invalid).status == 422
    end

    assert send_json(c, :post, @base <> "?foo=bar", @create).status == 422
    assert DataDestinationStore.list(c.store, @tenant) == []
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
