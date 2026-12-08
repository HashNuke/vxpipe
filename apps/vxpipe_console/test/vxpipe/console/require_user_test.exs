defmodule Vxpipe.Console.RequireUserTest do
  use ExUnit.Case, async: true

  import Plug.Test

  alias Vxpipe.Console.RequireUser

  defmodule Backend do
    def authenticate(_token) do
      {:ok,
       %{
         user_public_id: "member",
         account_kind: :member,
         grants: MapSet.new(["calls.read", "flows.read"]),
         assigned_tenants: %{"north" => :read},
         all_tenant_actions: MapSet.new()
       }}
    end
  end

  defmodule ServiceManager do
    def authenticate(_token) do
      {:ok,
       %{
         user_public_id: "manager",
         account_kind: :member,
         grants: MapSet.new(["tenant_services.read"]),
         assigned_tenants: %{"north" => :read},
         all_tenant_actions: MapSet.new()
       }}
    end
  end

  @token String.duplicate("x", 43)

  test "HTML pages apply tenant permissions before sending the application" do
    allowed =
      conn(:get, "/admin/tenants/north/flows")
      |> init_test_session(%{"vxpipe_user_session" => @token})
      |> RequireUser.call(backend: Backend)

    refute allowed.halted

    denied =
      conn(:get, "/admin/users")
      |> init_test_session(%{"vxpipe_user_session" => @token})
      |> RequireUser.call(backend: Backend)

    assert denied.status == 403
    assert denied.halted
  end

  test "a tenant reader cannot open or change installation tenant settings" do
    key = "NORTHAAAAAAAAAAA"

    page =
      conn(:get, "/tenants/#{key}/edit")
      |> init_test_session(%{"vxpipe_user_session" => @token})
      |> RequireUser.call(backend: Backend)

    assert page.status == 403

    for method <- [:get, :patch] do
      api =
        conn(method, "/admin/api/tenants/#{key}")
        |> init_test_session(%{"vxpipe_user_session" => @token})
        |> Vxpipe.Console.RequireUserAPI.call(backend: Backend)

      assert api.status == 403
    end
  end

  test "anonymous HTML requests redirect to email login" do
    result =
      conn(:get, "/admin")
      |> init_test_session(%{})
      |> RequireUser.call(backend: Backend)

    assert result.status == 302
    assert Plug.Conn.get_resp_header(result, "location") == ["/auth/login"]
    assert result.halted
  end

  test "tenant services page honors assigned tenant service reads" do
    allowed =
      conn(:get, "/admin/tenants/north/services")
      |> init_test_session(%{"vxpipe_user_session" => @token})
      |> RequireUser.call(backend: ServiceManager)

    refute allowed.halted

    denied =
      conn(:get, "/admin/tenants/south/services")
      |> init_test_session(%{"vxpipe_user_session" => @token})
      |> RequireUser.call(backend: ServiceManager)

    assert denied.status == 403
  end
end
