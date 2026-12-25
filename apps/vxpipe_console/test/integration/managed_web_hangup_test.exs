defmodule Vxpipe.Console.Integration.ManagedWebHangupTest do
  use ExUnit.Case, async: false

  import Phoenix.ConnTest
  import Plug.Conn
  import Vxpipe.Console.TestManagedWebCall
  alias Vxpipe.{CallEngine, Calls}
  alias Vxpipe.Gateway.{CallCleanup, CallCleanupRecovery, CallCleanupSupervisor}
  alias Vxpipe.Persistence.{ArchiveStore, Repo}

  @moduletag :integration
  @moduletag capture_log: true

  setup do
    options = configure()
    {:ok, tenant, key} = Calls.bootstrap_tenant("Local managed web acceptance", [:calls], options)
    {:ok, draft} = Calls.save_flow(tenant.key, source(), options)

    {:ok, published} =
      Calls.publish_flow(tenant.key, draft.flow_id, draft.revision, options)

    %{tenant: tenant.key, secret: key.secret, spec: published.flow_id, options: options}
  end

  test "persisted web admission and connected WebRTC finish through authorized durable hangup",
       c do
    active = start_call(c)
    connect(active.session_id)
    assert {:ok, snapshot} = CallCleanup.observe(active.tracker)

    [{root, _}] =
      Enum.filter(snapshot.resources, fn {_pid, resource} -> resource.kind == :web_rtc end)

    root_monitor = Process.monitor(root)
    tracker_monitor = Process.monitor(active.tracker)
    session_monitor = Process.monitor(active.session)

    response = request(c.secret, :post, active.base <> "/hangup", %{})
    assert %{"call_id" => id, "status" => status} = json_response(response, 200)
    assert id == active.call.id and status in ["ending", "ended"]
    assert get_resp_header(response, "cache-control") == ["no-store"]
    assert_receive {:DOWN, ^root_monitor, :process, ^root, :shutdown}, 5_000
    assert_receive {:DOWN, ^session_monitor, :process, _, :normal}, 5_000
    assert_receive {:DOWN, ^tracker_monitor, :process, _, :normal}, 5_000

    assert {:ok, stored} = Calls.fetch_call(c.tenant, id, c.options)
    assert stored.state == :ended
    assert stored.terminal_reason == :api_hangup
    assert stored.incarnation_id == active.call.incarnation_id
    assert stored.gateway_cleanup_completed_at == stored.ended_at
    assert %DateTime{} = stored.hangup_requested_at
    assert DateTime.compare(stored.ended_at, stored.started_at) != :lt
    assert {:ok, facts} = ArchiveStore.fetch_call_facts(Repo, c.tenant, id)
    assert Enum.any?(facts, &(&1.kind == :archive_stream_closed))
    assert {:error, :not_found} = Vxpipe.Gateway.Session.claim(active.session_id)
    assert {:error, :not_found} = CallCleanupSupervisor.lookup(active.binding)

    assert json_response(request(c.secret, :post, active.base <> "/hangup", %{}), 200) ==
             %{"call_id" => id, "status" => "ended"}

    assert request(c.secret, :post, active.base <> "/join-tokens", %{}).status == 409
    refute response.resp_body =~ "cleanup"
  end

  test "lost cleanup ownership remains durably unknown after exact shutdown and recovery", c do
    active = start_call(c)

    assert {:ok, room_monitor} =
             CallEngine.monitor_room_completion(
               c.tenant,
               active.call.room_id,
               active.call.incarnation_id
             )

    tracker_monitor = Process.monitor(active.tracker)
    session_monitor = Process.monitor(active.session)
    :ok = DynamicSupervisor.terminate_child(CallCleanupSupervisor, active.tracker)
    assert_receive {:DOWN, ^tracker_monitor, :process, _, :shutdown}, 5_000
    assert_receive {:DOWN, ^session_monitor, :process, _, :normal}, 5_000

    assert %{"error" => %{"code" => "call_hangup_unknown"}} =
             request(c.secret, :post, active.base <> "/hangup", %{}) |> json_response(503)

    assert_receive {:DOWN, ^room_monitor, :process, _, _}, 5_000
    assert {:ok, unresolved} = Calls.fetch_call(c.tenant, active.call.id, c.options)
    assert %DateTime{} = unresolved.hangup_requested_at
    assert unresolved.gateway_cleanup_completed_at == nil
    assert unresolved.state != :ended

    row =
      unresolved
      |> Map.take([
        :tenant_key,
        :room_id,
        :incarnation_id,
        :incarnation_binding_verified,
        :hangup_requested_at,
        :gateway_cleanup_required,
        :gateway_cleanup_completed_at
      ])
      |> Map.put(:call_id, unresolved.id)

    _ = CallCleanupRecovery.reconcile(row, c.options)
    assert {:error, :not_found} = CallCleanupSupervisor.lookup(active.binding)
    assert {:ok, after_recovery} = Calls.fetch_call(c.tenant, unresolved.id, c.options)
    assert after_recovery.gateway_cleanup_completed_at == nil
    assert after_recovery.state != :ended
    assert after_recovery.hangup_requested_at == unresolved.hangup_requested_at
  end

  defp source do
    %{
      "schema_version" => Vxpipe.CallEngine.FlowDefinition.schema_version(),
      "defaults" => %{"model_type" => "llm", "capabilities" => %{}},
      "incoming_call" => %{"caller" => "caller", "handled_by" => "listener"},
      "participants" =>
        Map.new(["caller", "listener"], fn name ->
          {name,
           %{
             "type" => "human",
             "connection" => %{
               "service" => "web",
               "mode" => "receive",
               "admission" => "start_call"
             }
           }}
        end)
    }
  end
end
