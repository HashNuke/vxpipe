defmodule Vxpipe.Console.CallInspectionJSONEndpointTest do
  use ExUnit.Case, async: false

  import Phoenix.ConnTest
  import Plug.Conn, only: [get_resp_header: 2, put_req_header: 3]

  alias Vxpipe.CallEngine.Flow.ConnectionIntent
  alias Vxpipe.CallEngine.ResolvedCallPlan
  alias Vxpipe.CallEngine.ResolvedCallPlan.{Capabilities, Participant}

  alias Vxpipe.Calls.{
    ArchiveStatus,
    CallDirectorySummary,
    CallDetailPage,
    CallHistory,
    CallSummary,
    PreparedCall,
    Tenant,
    UsageReport,
    VariableSnapshotHistory
  }

  alias Vxpipe.Console.Test.FakeUserIdentity
  alias Vxpipe.Console.TestCallInspectionBackend

  @endpoint Vxpipe.Console.Endpoint
  @tenant_key "tenantkey1234567"
  @call_id "call-public-id"

  setup do
    original_calls = Application.fetch_env!(:vxpipe_calls, Vxpipe.Calls)
    original_identity = Application.get_env(:vxpipe_console, :user_identity_backend)
    original_backend = Application.fetch_env!(:vxpipe_console, :call_inspection_backend)

    on_exit(fn ->
      Application.put_env(:vxpipe_calls, Vxpipe.Calls, original_calls)

      if original_identity,
        do: Application.put_env(:vxpipe_console, :user_identity_backend, original_identity),
        else: Application.delete_env(:vxpipe_console, :user_identity_backend)

      Application.put_env(:vxpipe_console, :call_inspection_backend, original_backend)
    end)

    Application.put_env(:vxpipe_console, :user_identity_backend, FakeUserIdentity)
    configure_admin_repository({:ok, {tenant(), call_directory_summary()}})

    :ok
  end

  test "requires the installation operator session" do
    assert json_response(https_get(route()), 401) == %{
             "error" => %{"code" => "session_required"}
           }
  end

  test "returns the latest database inspection as private JSON" do
    configure_backend(successful_responses())

    conn =
      authenticate()
      |> recycle()
      |> put_req_header("accept", "application/json")
      |> https_get(route())

    response = json_response(conn, 200)
    inspection = response["inspection"]

    assert response["tenant"] == %{
             "key" => @tenant_key,
             "name" => "Example tenant",
             "timezone" => "Asia/Kolkata"
           }

    assert response["flow"] == %{
             "id" => "flow-public-id",
             "name" => "Delivery rescheduling"
           }

    assert response["flow_revision"] == 1
    assert inspection["schema_version"] == 1
    assert inspection["call"]["id"] == @call_id
    assert inspection["participants"] |> List.first() |> Map.fetch!("id") == "caller-runtime"
    refute Map.has_key?(inspection, "older_cursor")
    refute Map.has_key?(inspection, "as_of")

    assert get_resp_header(conn, "content-type") == ["application/json; charset=utf-8"]
    assert get_resp_header(conn, "cache-control") == ["private, no-store"]
    refute conn.resp_body =~ "valid-api-key"

    assert_receive {:inspect_call, principal, @call_id, [limit: 1]}
    assert {:ok, @tenant_key} = Vxpipe.Calls.CallReadAccess.tenant_key(principal)
    assert_receive {:fetch_prepared_call, @tenant_key, @call_id, []}
    assert_receive {:fetch_call_history, _, @call_id, []}
    assert_receive {:usage_report, _, @call_id, []}
    refute_receive {:inspect_live_call, _, _, _}
  end

  test "returns authoritative lifecycle timing for an ended call" do
    ended_at = ~U[2026-09-16 09:01:31Z]
    call = %{call_summary() | state: :ended, ended_at: ended_at, terminal_reason: :completed}

    prepared = %{
      prepared_call()
      | state: :ended,
        ended_at: ended_at,
        terminal_reason: :completed
    }

    responses =
      successful_responses()
      |> Map.put(:inspect_call, {:ok, %{detail_page() | call: call}})
      |> Map.put(:fetch_prepared_call, {:ok, prepared})

    configure_backend(responses)

    response = authenticate() |> recycle() |> https_get(route()) |> json_response(200)
    response = response["inspection"]

    assert response["call"]["state"] == "ended"
    assert response["call"]["duration_ms"] == 90_000
    assert response["call"]["terminal_reason"] == "completed"
  end

  test "does not distinguish a missing or cross-tenant call" do
    configure_backend(%{inspect_call: {:error, :call_not_found}})

    conn = authenticate() |> recycle() |> https_get(route())

    assert %{"error" => %{"code" => "call_not_found"}} = json_response(conn, 404)
    assert get_resp_header(conn, "cache-control") == ["private, no-store"]
    refute conn.resp_body =~ @tenant_key
  end

  test "does not inspect a call through another tenant namespace" do
    configure_admin_repository({:error, :call_not_found})
    configure_backend(%{inspect_call: {:error, :call_not_found}})

    conn =
      authenticate()
      |> recycle()
      |> https_get("/api/tenants/other-tenant-key/calls/#{@call_id}")

    assert json_response(conn, 404) == %{"error" => %{"code" => "call_not_found"}}
  end

  test "does not distinguish a missing tenant from a missing call" do
    configure_admin_repository({:error, :tenant_not_found})

    conn = authenticate() |> recycle() |> https_get(route())

    assert json_response(conn, 404) == %{"error" => %{"code" => "call_not_found"}}
  end

  test "maps an invalid inspection request to bad request" do
    configure_backend(%{inspect_call: {:error, :invalid_call_inspection_request}})

    conn = authenticate() |> recycle() |> https_get(route())

    assert %{"error" => %{"code" => "invalid_call_inspection"}} =
             json_response(conn, 400)
  end

  test "maps unavailable database state without exposing the internal reason" do
    configure_backend(%{inspect_call: {:error, :repository_unavailable}})

    conn = authenticate() |> recycle() |> https_get(route())

    assert %{"error" => %{"code" => "call_inspection_unavailable"}} =
             json_response(conn, 503)

    refute conn.resp_body =~ "repository_unavailable"
    assert get_resp_header(conn, "cache-control") == ["private, no-store"]
  end

  test "polling shares the detail snapshot without the directory envelope" do
    configure_backend(successful_responses())
    conn = authenticate() |> recycle() |> https_get(route() <> "/inspection")
    result = json_response(conn, 200)
    assert result["call"]["id"] == @call_id
    assert result["schema_version"] == 1
    refute Map.has_key?(result, "inspection")
    assert get_resp_header(conn, "cache-control") == ["private, no-store"]
  end

  test "shared detail query validates context and inspection revision agreement" do
    configure_backend(successful_responses())
    actor = FakeUserIdentity.principal()

    assert {:ok, context, inspection} =
             Vxpipe.Console.CallInspectionQuery.fetch(actor, @tenant_key, @call_id)

    assert context.call.flow_revision == inspection.call.flow_revision

    changed = %{call_directory_summary() | flow_revision: 2}
    configure_admin_repository({:ok, {tenant(), changed}})

    assert {:error, :call_inspection_unavailable} =
             Vxpipe.Console.CallInspectionQuery.fetch(actor, @tenant_key, @call_id)
  end

  defp route, do: "/api/tenants/#{@tenant_key}/calls/#{@call_id}"

  defp authenticate do
    post(build_conn(), "https://localhost/auth/api/login", %{
      "email" => FakeUserIdentity.email(),
      "password" => FakeUserIdentity.password()
    })
  end

  defp https_get(conn \\ build_conn(), path), do: get(conn, "https://localhost#{path}")

  defp configure_backend(responses) do
    Application.put_env(
      :vxpipe_console,
      :call_inspection_backend,
      {TestCallInspectionBackend, {self(), responses}}
    )
  end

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

  defp tenant do
    %Tenant{
      key: @tenant_key,
      name: "Example tenant",
      timezone: "Asia/Kolkata",
      inserted_at: ~U[2026-09-17 01:00:00Z]
    }
  end

  defp call_directory_summary do
    %CallDirectorySummary{
      id: @call_id,
      flow_id: "flow-public-id",
      flow_name: "Delivery rescheduling",
      flow_revision: 1,
      state: :running,
      created_at: ~U[2026-09-16 09:00:00Z],
      started_at: ~U[2026-09-16 09:00:01Z],
      ended_at: nil,
      terminal_reason: nil,
      archive_state: :unconfirmed
    }
  end

  defp successful_responses do
    %{
      inspect_call: {:ok, detail_page()},
      fetch_prepared_call: {:ok, prepared_call()},
      fetch_call_history:
        {:ok, CallHistory.new([], %VariableSnapshotHistory{snapshots: [], latest: nil})},
      usage_report: {:ok, %UsageReport{amounts: [], totals: []}}
    }
  end

  defp detail_page do
    %CallDetailPage{
      call: call_summary(),
      timeline: [],
      next_cursor: nil,
      archive_status: ArchiveStatus.from_facts([]),
      persisted_variable_revision: 0
    }
  end

  defp call_summary do
    %CallSummary{
      id: @call_id,
      tenant_key: @tenant_key,
      flow_id: "flow-public-id",
      flow_revision: 1,
      state: :running,
      created_at: ~U[2026-09-16 09:00:00Z],
      started_at: ~U[2026-09-16 09:00:01Z],
      ended_at: nil,
      terminal_reason: nil,
      latest_variable_revision: 0
    }
  end

  defp prepared_call do
    %PreparedCall{
      id: @call_id,
      tenant_key: @tenant_key,
      flow_id: "flow-public-id",
      flow_revision: 1,
      schema_version: "20260915.01",
      participant_routes: %{},
      entry_caller: "caller",
      entry_receiver: "caller",
      initial_variables: %{},
      plan: resolved_plan(),
      plan_digest: <<0>>,
      state: :running,
      room_id: "room-public-id",
      created_at: ~U[2026-09-16 09:00:00Z],
      started_at: ~U[2026-09-16 09:00:01Z],
      ended_at: nil,
      incarnation_id: "incarnation-public-id",
      terminal_reason: nil
    }
  end

  defp resolved_plan do
    %ResolvedCallPlan{
      flow_id: "flow-public-id",
      flow_revision: 1,
      schema_version: "20260915.01",
      tenant_id: @tenant_key,
      actor_id: "actor-public-id",
      call_id: @call_id,
      room_id: "room-public-id",
      transport: :web,
      entry_caller: "caller",
      entry_receiver: "caller",
      opening_audio: nil,
      media_policy: nil,
      participants: %{"caller" => caller()},
      transfer_policy: nil,
      call_variables: nil,
      tool_visibility: nil,
      max_duration_ms: 120_000
    }
  end

  defp caller do
    %Participant{
      flow_key: "caller",
      participant_id: "caller-runtime",
      activation_id: nil,
      kind: :human,
      description: nil,
      connection: %ConnectionIntent{
        service: :web,
        mode: :receive,
        admission: :start_call,
        number: nil,
        number_from_variable: nil
      },
      transfer_notice: nil,
      prompt: nil,
      first_message: nil,
      first_message_text: nil,
      capabilities: %Capabilities{},
      while_present: nil,
      tools: %{},
      transfers: [],
      transfer_history: nil,
      variable_permissions: nil
    }
  end
end
