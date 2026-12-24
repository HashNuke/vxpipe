defmodule Vxpipe.Console.MCPListedConnectionEndpointTest do
  use ExUnit.Case, async: false
  import Phoenix.ConnTest
  import Plug.Conn, only: [put_req_header: 3]
  alias Vxpipe.Calls.Administration
  alias Vxpipe.Console.IntegrationsDirectory.{Listing, Request}
  alias Vxpipe.Console.Test.FakeUserIdentity
  alias Vxpipe.Persistence.{CredentialKeyring, CredentialStore, Repo}
  alias Vxpipe.Persistence.MCP.ConnectionStore
  @endpoint Vxpipe.Console.Endpoint
  @example Path.expand(
             "../../../../../docs/assets/integrations/integrations-directory.example.json",
             __DIR__
           )

  setup do
    if is_nil(Process.whereis(Repo)), do: start_supervised!(Repo)
    owner = Ecto.Adapters.SQL.Sandbox.start_owner!(Repo, shared: true)
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.stop_owner(owner) end)
    {:ok, keyring} = CredentialKeyring.new("test", %{"test" => :crypto.strong_rand_bytes(32)})
    context = [repo: Repo, keyring: keyring]

    {:ok, tenant, _} =
      Administration.bootstrap_tenant("Listed MCP", [:admin],
        credential_repository: {CredentialStore, Repo}
      )

    {:ok, other, _} =
      Administration.bootstrap_tenant("Other tenant", [:admin],
        credential_repository: {CredentialStore, Repo}
      )

    page =
      @example
      |> File.read!()
      |> JSON.decode!()
      |> Map.put("installation_version", Request.installation_version())
      |> Map.update!("items", fn items ->
        Enum.map(
          items,
          &put_in(&1, ["connection", "authentication"], %{
            "type" => "api_key",
            "header_name" => "X-API-Key"
          })
        )
      end)

    directory = start_supervised!({Agent, fn -> page end})
    supervisor = start_supervised!({Task.Supervisor, []})

    runner =
      start_supervised!(
        {Vxpipe.MCP.PreflightRunner, name: nil, task_supervisor: supervisor, interval: 0}
      )

    parent = self()

    protocol = [
      preflight_runner: runner,
      listing_options: [
        fetcher: fn :integrations, params ->
          send(parent, {:directory_request, params})

          case Agent.get(directory, & &1) do
            :offline -> {:error, :unavailable}
            page -> {:ok, %{body: page}}
          end
        end
      ],
      connection_check: fn scoped_tenant, configuration ->
        assert scoped_tenant in [tenant.key, other.key]

        expected =
          if scoped_tenant == tenant.key,
            do: "https://calendar.example.test/mcp",
            else: "https://eu.example.test/mcp"

        assert configuration.endpoint == expected

        assert {:ok, [{"x-api-key", _value}]} =
                 Vxpipe.MCP.Authentication.headers(configuration.authentication)

        send(parent, :mcp_checked)

        {:ok,
         %{
           server_name: "Protocol name",
           catalog: [%{"name" => "events", "inputSchema" => %{"type" => "object"}}]
         }}
      end
    ]

    previous_identity = Application.get_env(:vxpipe_console, :user_identity_backend)
    previous_calls = Application.fetch_env!(:vxpipe_calls, Vxpipe.Calls)
    Application.put_env(:vxpipe_console, :user_identity_backend, FakeUserIdentity)

    Application.put_env(
      :vxpipe_calls,
      Vxpipe.Calls,
      Keyword.merge(previous_calls,
        credential_repository: {CredentialStore, Repo},
        mcp_connection_repository: {ConnectionStore, context},
        mcp_connection_probe: {Vxpipe.Console.MCPConnectionProbe, protocol}
      )
    )

    on_exit(fn ->
      Application.put_env(:vxpipe_console, :user_identity_backend, previous_identity)
      Application.put_env(:vxpipe_calls, Vxpipe.Calls, previous_calls)
    end)

    session =
      build_conn()
      |> post("https://localhost/auth/api/login", %{
        email: FakeUserIdentity.email(),
        password: FakeUserIdentity.password()
      })
      |> recycle()
      |> get("https://localhost/account")

    [_, csrf] = Regex.run(~r/<meta name="csrf-token" content="([^"]+)"/, session.resp_body)
    [entry] = page["items"]

    %{
      tenant: tenant.key,
      other: other.key,
      context: context,
      directory: directory,
      session: session,
      csrf: csrf,
      path: "/api/tenants/#{tenant.key}/mcp-connections",
      reference: Listing.reference(page, entry, %{"category" => "calendar", "limit" => 1})
    }
  end

  test "tenants select independently and reject stale, substituted and duplicate targets before probing",
       data do
    us = "https://calendar.example.test/mcp"
    eu = "https://eu.example.test/mcp"

    select = %{
      "type" => "select",
      "label" => "Region",
      "options" => [%{"label" => "US", "value" => us}, %{"label" => "EU", "value" => eu}]
    }

    Agent.update(data.directory, fn page ->
      Map.update!(page, "items", fn [item] ->
        [put_in(item, ["connection", "endpoint"], select)]
      end)
    end)

    input = %{
      "listing" => data.reference,
      "credentials" => credentials("initial"),
      "endpoint_choice" => us
    }

    for bad <- [
          Map.delete(input, "endpoint_choice"),
          Map.put(input, "endpoint_choice", "https://other.example.test/mcp"),
          put_in(input, ["listing", "entry_revision"], 2)
        ] do
      assert request(data, :post, data.path, bad).status in [422, 503]
      refute_received :mcp_checked
    end

    for {tenant, url} <- [{data.tenant, us}, {data.other, eu}] do
      path = "/api/tenants/#{tenant}/mcp-connections"

      connection =
        request(data, :post, path, %{input | "endpoint_choice" => url})
        |> json_response(201)
        |> Map.fetch!("connection")

      assert connection["endpoint"] == url
      assert connection["directory_entry"]["endpoint"] == url
      assert_receive :mcp_checked
    end

    assert request(data, :post, data.path, %{input | "endpoint_choice" => eu}).status == 409
    refute_received :mcp_checked
    Agent.update(data.directory, fn _ -> :offline end)
    assert {:ok, [saved]} = ConnectionStore.list(data.context, data.tenant)
    assert saved.endpoint == us

    path = data.path <> "/" <> saved.id
    assert request(data, :delete, path, %{"generation" => 1}).status == 200
    fresh = %{"generation" => 2, "credentials" => credentials("fresh")}

    assert request(data, :post, path <> "/reconnect", Map.put(fresh, "endpoint_choice", eu)).status ==
             422

    refute_received :mcp_checked

    restored = request(data, :post, path <> "/reconnect", fresh) |> json_response(200)
    assert restored["connection"]["directory_entry"]["endpoint"] == us
    assert_receive :mcp_checked
  end

  test "changed listing recipes find connected and revoked identities before credential validation",
       data do
    input = %{"listing" => data.reference, "credentials" => credentials("initial")}

    created =
      request(data, :post, data.path, input) |> json_response(201) |> Map.fetch!("connection")

    assert_receive {:directory_request, _}
    assert_receive :mcp_checked

    Agent.update(data.directory, fn page ->
      Map.update!(page, "items", fn [item] ->
        [
          item
          |> Map.put("revision", 2)
          |> put_in(["connection", "endpoint"], "https://changed.example.test/mcp")
          |> put_in(["connection", "authentication"], %{"type" => "basic"})
        ]
      end)
    end)

    input = put_in(input, ["listing", "entry_revision"], 2)
    calls = Application.fetch_env!(:vxpipe_calls, Vxpipe.Calls)

    Application.put_env(
      :vxpipe_calls,
      Vxpipe.Calls,
      Keyword.put(calls, :mcp_connection_repository, {ConnectionStore, [repo: Repo]})
    )

    assert request(data, :post, data.path, input) |> json_response(409) ==
             %{"error" => %{"code" => "mcp_connection_exists", "connection_id" => created["id"]}}

    assert_receive {:directory_request, _}
    refute_received :mcp_checked

    assert request(data, :delete, data.path <> "/" <> created["id"], %{"generation" => 1})
           |> json_response(200)

    assert request(data, :post, data.path, input) |> json_response(409) ==
             %{
               "error" => %{
                 "code" => "mcp_reconnect_required",
                 "connection_id" => created["id"],
                 "generation" => 2
               }
             }

    assert_receive {:directory_request, _}
    refute_received :mcp_checked

    assert {:ok, retained} =
             ConnectionStore.get_retained([repo: Repo], data.tenant, created["id"])

    assert retained.endpoint == created["endpoint"]
    assert retained.directory_entry == created["directory_entry"]
    assert retained.namespace == created["namespace"]
  end

  test "existing tenant routes preserve listed identity and credentials through a directory outage",
       data do
    input = %{
      "listing" => data.reference,
      "endpoint" => "https://untrusted.example.test/mcp",
      "auth_method" => "none",
      "credentials" => credentials("initial")
    }

    created =
      request(data, :post, data.path, input) |> json_response(201) |> Map.fetch!("connection")

    assert created["server_name"] == "Example Calendar"
    assert created["directory_id"] == "example-directory/example-calendar"
    assert created["auth_method"] == "headers"
    assert created["generation"] == 1
    entry = created["directory_entry"]
    id = created["id"]
    path = data.path <> "/" <> id

    assert_receive {:directory_request,
                    %{"category" => "calendar", "scope" => "tenant", "limit" => 1}}

    assert_receive :mcp_checked
    assert_saved_key(data, id, "initial")
    Agent.update(data.directory, fn _ -> :offline end)

    detail = data.session |> recycle() |> get("https://localhost" <> path) |> json_response(200)
    assert detail["connection"]["directory_entry"] == entry
    refute inspect(detail) =~ "initial"

    updated =
      request(data, :patch, path, %{
        "generation" => 1,
        "endpoint" => "https://untrusted.example.test/mcp",
        "auth_method" => "bearer",
        "credentials" => credentials("replacement")
      })
      |> json_response(200)
      |> Map.fetch!("connection")

    assert updated["directory_entry"] == entry
    assert updated["id"] == id
    assert updated["generation"] == 2
    assert_receive :mcp_checked
    assert_saved_key(data, id, "replacement")

    refreshed =
      request(data, :patch, path, %{"generation" => 2, "refresh_tools" => true})
      |> json_response(200)

    assert refreshed["connection"]["directory_entry"] == entry
    assert refreshed["connection"]["server_name"] == "Example Calendar"
    assert refreshed["connection"]["generation"] == 2
    assert_receive :mcp_checked

    revoked = request(data, :delete, path, %{"generation" => 2}) |> json_response(200)
    assert revoked["connection"]["directory_entry"] == entry
    assert revoked["connection"]["generation"] == 3

    # Reconnect review must work without keys or directory access. It never restores secrets.
    calls = Application.fetch_env!(:vxpipe_calls, Vxpipe.Calls)

    Application.put_env(
      :vxpipe_calls,
      Vxpipe.Calls,
      Keyword.put(calls, :mcp_connection_repository, {ConnectionStore, [repo: Repo]})
    )

    detail =
      data.session
      |> recycle()
      |> get("https://localhost" <> path <> "?retained_generation=3")
      |> json_response(200)
      |> Map.fetch!("connection")

    assert detail["directory_entry"] == entry
    assert detail["status"] == "revoked"
    assert detail["generation"] == 3
    assert detail["can_edit"] == true
    refute Map.has_key?(detail, "tools")
    refute Map.has_key?(detail, "secrets")

    assert data.session |> recycle() |> get("https://localhost" <> path) |> json_response(404)

    assert data.session
           |> recycle()
           |> get(
             "https://localhost/api/tenants/#{data.other}/mcp-connections/#{id}?retained_generation=3"
           )
           |> json_response(404)

    refute_received :mcp_checked
    refute_received {:directory_request, _}
    Application.put_env(:vxpipe_calls, Vxpipe.Calls, calls)

    restored =
      request(data, :post, path <> "/reconnect", %{
        "generation" => 3,
        "credentials" => credentials("fresh")
      })
      |> json_response(200)
      |> Map.fetch!("connection")

    assert restored["directory_entry"] == entry
    assert restored["id"] == id
    assert restored["namespace"] == created["namespace"]
    assert restored["generation"] == 4
    assert_receive :mcp_checked
    assert_saved_key(data, id, "fresh")

    stale =
      request(data, :patch, path, %{"generation" => 2, "credentials" => credentials("stale")})

    assert json_response(stale, 409)["error"]["code"] == "stale_mcp_connection"
    other_path = "/api/tenants/#{data.other}/mcp-connections/#{id}"

    assert data.session
           |> recycle()
           |> get("https://localhost" <> other_path)
           |> json_response(404)

    refute_received :mcp_checked
    refute_received {:directory_request, _}
  end

  defp credentials(value), do: %{"headers" => [%{"name" => "Browser-Override", "value" => value}]}

  defp assert_saved_key(data, id, value) do
    assert {:ok, resolved} = ConnectionStore.resolve(data.context, data.tenant, id)
    assert resolved.secrets == %{"headers" => [%{"name" => "X-API-Key", "value" => value}]}
  end

  defp request(data, method, path, body) do
    conn = data.session |> recycle() |> put_req_header("x-csrf-token", data.csrf)
    conn = %{conn | private: Map.delete(conn.private, :plug_skip_csrf_protection)}
    url = "https://localhost" <> path

    case method do
      :post -> post(conn, url, body)
      :patch -> patch(conn, url, body)
      :delete -> delete(conn, url, body)
    end
  end
end
