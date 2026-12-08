defmodule Vxpipe.Console.AdminCallsEndpointTest do
  use ExUnit.Case, async: false

  import Phoenix.ConnTest

  alias Vxpipe.Calls.{CallDirectorySummary, FlowFilter, Tenant}
  alias Vxpipe.Console.Test.FakeUserIdentity

  @endpoint Vxpipe.Console.Endpoint
  @tenant_key "AAAAAAAAAAAAAAAA"

  setup do
    original_calls = Application.fetch_env!(:vxpipe_calls, Vxpipe.Calls)
    original_backend = Application.get_env(:vxpipe_console, :user_identity_backend)

    on_exit(fn ->
      Application.put_env(:vxpipe_calls, Vxpipe.Calls, original_calls)

      if original_backend,
        do: Application.put_env(:vxpipe_console, :user_identity_backend, original_backend),
        else: Application.delete_env(:vxpipe_console, :user_identity_backend)
    end)

    Application.put_env(:vxpipe_console, :user_identity_backend, FakeUserIdentity)
    :ok
  end

  test "returns one filtered tenant call page to an installation operator" do
    tenant = %Tenant{
      key: @tenant_key,
      name: "Example tenant",
      inserted_at: ~U[2026-09-17 01:00:00Z]
    }

    flows = [
      %FlowFilter{id: "delivery-rescheduling", name: "Delivery rescheduling"}
    ]

    calls = [
      %CallDirectorySummary{
        id: "018f27cb-6f87-7d1c-a61f-8873cb667342",
        flow_id: "delivery-rescheduling",
        flow_name: "Delivery rescheduling",
        flow_revision: 3,
        state: :running,
        created_at: ~U[2026-09-17 02:20:00Z],
        started_at: ~U[2026-09-17 02:20:03Z],
        ended_at: nil,
        terminal_reason: nil,
        archive_state: :unconfirmed,
        direction: :incoming,
        phone_number: "+15550001001"
      },
      %CallDirectorySummary{
        id: "018f27a2-51d5-77c9-a44f-e5c648bf8495",
        flow_id: "delivery-rescheduling",
        flow_name: "Delivery rescheduling",
        flow_revision: 2,
        state: :failed,
        created_at: ~U[2026-09-17 02:10:00Z],
        started_at: ~U[2026-09-17 02:10:03Z],
        ended_at: ~U[2026-09-17 02:10:04Z],
        terminal_reason: :session_start_failed,
        archive_state: :incomplete,
        direction: :outgoing,
        phone_number: "+15550001002"
      }
    ]

    configure_admin_repository({:ok, {tenant, flows, false, calls, 26}})

    conn =
      authenticate()
      |> recycle()
      |> get("/api/tenants/#{@tenant_key}/calls?page=2&flow_id=delivery-rescheduling")

    assert json_response(conn, 200) == %{
             "tenant" => %{
               "key" => @tenant_key,
               "name" => "Example tenant",
               "timezone" => "UTC"
             },
             "flows" => [
               %{"id" => "delivery-rescheduling", "name" => "Delivery rescheduling"}
             ],
             "flows_truncated" => false,
             "selected_flow_id" => "delivery-rescheduling",
             "calls" => [
               %{
                 "id" => "018f27cb-6f87-7d1c-a61f-8873cb667342",
                 "flow_id" => "delivery-rescheduling",
                 "flow_name" => "Delivery rescheduling",
                 "flow_revision" => 3,
                 "state" => "ongoing",
                 "direction" => "incoming",
                 "phone_number" => "+15550001001",
                 "created_at" => "2026-09-17T02:20:00Z",
                 "duration_ms" => nil
               },
               %{
                 "id" => "018f27a2-51d5-77c9-a44f-e5c648bf8495",
                 "flow_id" => "delivery-rescheduling",
                 "flow_name" => "Delivery rescheduling",
                 "flow_revision" => 2,
                 "state" => "ended",
                 "direction" => "outgoing",
                 "phone_number" => "+15550001002",
                 "created_at" => "2026-09-17T02:10:00Z",
                 "duration_ms" => 1000
               }
             ],
             "pagination" => %{
               "page" => 2,
               "page_size" => 25,
               "total" => 26,
               "total_pages" => 2
             }
           }

    assert_received {:operator_calls_requested, @tenant_key, "delivery-rescheduling", 25, 25}
  end

  test "keeps missing resources, unavailable storage, invalid input, and anonymous access distinct" do
    for reason <- [:tenant_not_found, :flow_not_found] do
      configure_admin_repository({:error, reason})

      missing =
        authenticate()
        |> recycle()
        |> https_get("/api/tenants/#{@tenant_key}/calls?flow_id=missing")

      assert json_response(missing, 404) == %{
               "error" => %{"code" => "call_directory_not_found"}
             }
    end

    configure_admin_repository({:error, :database_unavailable})

    unavailable =
      authenticate() |> recycle() |> https_get("/api/tenants/#{@tenant_key}/calls")

    assert json_response(unavailable, 503) == %{
             "error" => %{"code" => "call_directory_unavailable"}
           }

    invalid =
      authenticate()
      |> recycle()
      |> get("/api/tenants/#{@tenant_key}/calls?flow_id[]=invalid")

    assert json_response(invalid, 422) == %{"error" => %{"code" => "invalid_filter"}}

    anonymous = https_get("/api/tenants/#{@tenant_key}/calls")

    assert json_response(anonymous, 401) == %{
             "error" => %{"code" => "session_required"}
           }
  end

  test "searches tenant flow choices with a bounded page" do
    configure_admin_repository({:ok, {[%FlowFilter{id: "intake", name: "Intake"}], true}})

    conn =
      authenticate()
      |> recycle()
      |> get("/api/tenants/#{@tenant_key}/calls/flow-options?q=intake&page=2")

    assert json_response(conn, 200) == %{
             "options" => [%{"id" => "intake", "name" => "Intake"}],
             "has_more" => true
           }

    assert_received {:flow_search, @tenant_key, "intake", 25, 25}

    invalid =
      authenticate()
      |> recycle()
      |> get("/api/tenants/#{@tenant_key}/calls/flow-options?q[]=bad")

    assert json_response(invalid, 422)["error"]["code"] == "invalid_search"
    anonymous = https_get("/api/tenants/#{@tenant_key}/calls/flow-options")
    assert json_response(anonymous, 401)
  end

  defp authenticate do
    post(build_conn(), "https://localhost/auth/api/login", %{
      "email" => FakeUserIdentity.email(),
      "password" => FakeUserIdentity.password()
    })
  end

  defp https_get(conn \\ build_conn(), path), do: get(conn, "https://localhost#{path}")

  defp configure_admin_repository(result) do
    settings = Application.fetch_env!(:vxpipe_calls, Vxpipe.Calls)

    Application.put_env(
      :vxpipe_calls,
      Vxpipe.Calls,
      Keyword.put(
        settings,
        :admin_repository,
        {Vxpipe.Console.Test.AdminRepository, {self(), result}}
      )
    )
  end
end
