defmodule Vxpipe.Gateway.Telephony.OutgoingLegTest do
  use ExUnit.Case, async: false

  alias Vxpipe.CallEngine.Telephony.{Dial, EndLeg, Event, LegReference, OutboundLegRequest}

  alias Vxpipe.Gateway.Telephony.{
    CallIngress,
    ConfiguredService,
    DialSupervisor,
    LegSupervisor,
    MediaAdmission,
    OutgoingLeg,
    OutgoingLegConnector,
    OutgoingLegReference,
    ServiceRegistry
  }

  setup do
    media_admission = start_supervised!({MediaAdmission, name: nil})
    leg_id = "outgoing-#{System.unique_integer([:positive, :monotonic])}"

    on_exit(fn -> LegSupervisor.stop_outgoing(leg_id) end)

    %{leg_id: leg_id, media_admission: media_admission}
  end

  def public_url, do: raise("direct transport tried to resolve an HTTP callback")

  test "direct connector dials and terminates without a public origin or socket reservation", c do
    options = service_options(self(), connection_type: "memory", public_base_url: nil)
    repository = Vxpipe.Gateway.TestTelephonyServiceRepository

    registry =
      repository.registry(enabled: true, services: [options], public_url_provider: __MODULE__)

    assert {:error, :service_not_found} = ServiceRegistry.fetch(registry, options[:ingress_key])

    request = %{
      request()
      | service_reference: repository.reference(options),
        purpose: :initial,
        room_owner: self(),
        attempt_id: make_ref()
    }

    config = [leg_id: fn -> c.leg_id end, media_admission: :forbidden, service_registry: registry]

    assert {:ok, %OutgoingLegReference{leg: leg}} =
             OutgoingLegConnector.connect(config, request, 2_000)

    assert_receive {:memory_dial, %Dial{media_url: nil, callback_url: nil}}
    monitor = Process.monitor(leg)

    assert {:error, :telephony_leg_mismatch} =
             OutgoingLeg.dispatch(leg, ended_event(:hangup), 1_000)

    assert :ok = OutgoingLeg.disconnect(leg, 1_000)
    assert :ok = OutgoingLeg.disconnect(leg, 1_000)
    assert_receive {:telephony_end, ^leg, "outbound-attempt", _}, 1_000
    refute_received {:telephony_end, ^leg, _, _}
    assert :ok = OutgoingLeg.dispatch(leg, direct_event(ended_event(:hangup)), 1_000)
    assert_receive {:DOWN, ^monitor, :process, ^leg, :normal}, 2_000
  end

  test "a late direct acceptance after cancellation ends once without redial", c do
    observer = self()

    options =
      service_options(observer,
        connection_type: "memory",
        api_key: "hold:#{:erlang.pid_to_list(observer)}",
        public_base_url: nil
      )

    repository = Vxpipe.Gateway.TestTelephonyServiceRepository
    registry = repository.registry(enabled: true, services: [options])

    request = %{
      request()
      | service_reference: repository.reference(options),
        purpose: :initial,
        room_owner: observer,
        attempt_id: make_ref()
    }

    config = [leg_id: fn -> c.leg_id end, media_admission: :forbidden, service_registry: registry]

    assert {:error, _} =
             OutgoingLegConnector.connect(config, %{request | tenant_id: "other-tenant"}, 1_000)

    refute_received {:pending_direct, _}

    start_supervised!(
      {Task,
       fn ->
         send(observer, {:direct_result, OutgoingLegConnector.connect(config, request, 250)})
       end}
    )

    assert_receive {:pending_direct, worker}, 1_000
    assert_receive {:direct_result, {:ok, %{leg: leg} = reference, :unknown}}, 1_000
    monitor = Process.monitor(leg)
    assert :ok = OutgoingLegConnector.disconnect(config, reference)
    send(worker, :accept_direct)
    assert_receive {:memory_dial, _}, 1_000
    assert_receive {:telephony_end, ^leg, "outbound-attempt", :call_cancelled}, 1_000
    assert :ok = OutgoingLeg.dispatch(leg, direct_event(ended_event(:hangup)), 1_000)
    assert_receive {:DOWN, ^monitor, :process, ^leg, :normal}, 2_000
    refute_received {:memory_dial, _}
    refute_received {:telephony_end, _, _, _}
  end

  test "direct peer loss fences the connection and reports an uncertain end once", c do
    {peer, leg, monitor} = connect_peer(c)

    assert {:error, :telephony_leg_mismatch} =
             OutgoingLeg.dispatch(leg, ended_event(:hangup), 1_000)

    Process.exit(peer, :kill)
    assert_receive {:vxpipe_outbound_leg, _, ^leg, {:ended, :failed}}, 2_000
    refute_received {:memory_dial, _}
    assert_receive {:DOWN, ^monitor, :process, ^leg, :normal}, 2_000
  end

  test "unacknowledged direct hangup fails within the five second deadline", c do
    {_peer, leg, monitor} = connect_peer(c)
    assert :ok = OutgoingLeg.disconnect(leg, 1_000)
    assert_receive {:telephony_end, ^leg, "outbound-attempt", :call_cancelled}, 1_000
    assert_receive {:vxpipe_outbound_leg, _, ^leg, {:ended, :failed}}, 6_000
    assert_receive {:DOWN, ^monitor, :process, ^leg, :normal}, 1_000
    refute_received {:memory_dial, _}
  end

  defp connect_peer(c) do
    peer = start_supervised!({Vxpipe.Gateway.MemoryPeer, self()}, restart: :temporary)
    options = service_options(peer, connection_type: "memory", public_base_url: nil)
    repository = Vxpipe.Gateway.TestTelephonyServiceRepository
    registry = repository.registry(enabled: true, services: [options])

    request = %{
      request()
      | service_reference: repository.reference(options),
        purpose: :initial,
        room_owner: self(),
        attempt_id: make_ref()
    }

    config = [leg_id: fn -> c.leg_id end, media_admission: :forbidden, service_registry: registry]

    assert {:ok, %OutgoingLegReference{leg: leg}} =
             OutgoingLegConnector.connect(config, request, 2_000)

    assert_receive {:memory_dial, %Dial{media_url: nil, callback_url: nil}}
    monitor = Process.monitor(leg)
    assert_receive {:attached, %{leg: ^leg}}

    {peer, leg, monitor}
  end

  test "managed connector propagates exact membership into media and waits for final storage",
       c do
    managed = managed_room()
    observer = self()

    result = fn observation ->
      if observation.outcome == :failed do
        send(observer, {:blocked_final_store, self()})
        receive do: (:release -> {:ok, observation})
      else
        {:ok, observation}
      end
    end

    registry =
      Vxpipe.Gateway.TestTelephonyServiceRepository.registry(
        enabled: true,
        services: [service_options(self())]
      )

    options =
      [leg_id: fn -> c.leg_id end, media_admission: c.media_admission, service_registry: registry] ++
        managed_options(managed, result)

    assert {:ok, %OutgoingLegReference{leg: leg}} =
             OutgoingLegConnector.connect(options, managed.request, 1_000)

    assert_receive {:test_telephony_dial, dial}
    assert {:ok, binding} = consume_media(c.media_admission, dial.media_url, service(self(), []))
    assert binding.cleanup_binding == managed.binding

    assert %{owner: ^leg, acknowledgement: :pending} =
             Map.fetch!(Vxpipe.Gateway.CallCleanup.snapshot(managed.tracker).resources, leg)

    monitor = Process.monitor(leg)
    assert :ok = OutgoingLeg.dispatch(leg, ended_event(:hangup), 1_000)
    assert_receive {:blocked_final_store, worker}, 1_000
    on_exit(fn -> send(worker, :release) end)
    assert :ok = stop_managed_room(managed)
    assert {:ok, ^leg} = LegSupervisor.lookup_outgoing(c.leg_id)
    send(worker, :release)
    assert_receive {:DOWN, ^monitor, :process, ^leg, :normal}, 1_000
    await_cleanup_complete(managed.tracker)
  end

  for availability <- [:missing, :sealed] do
    test "managed #{availability} tracker fails before dial but retains final usage", c do
      managed = managed_room(unquote(availability))
      assert {:ok, leg} = start_managed_leg(c, managed, service(self(), []))
      monitor = Process.monitor(leg)
      assert {:error, :cleanup_unavailable} = OutgoingLeg.await(leg, 1_000)
      assert_receive {:stored_carrier_usage, %{outcome: :failed}}, 1_000
      refute_received {:test_telephony_dial, _}
      assert :ok = stop_managed_room(managed)
      assert_receive {:DOWN, ^monitor, :process, ^leg, :normal}, 1_000
    end
  end

  test "foreign managed scope is rejected before usage or media effects", c do
    managed = managed_room()

    options =
      managed_options(managed)
      |> Keyword.put(:cleanup_scope, %{managed.scope | call_id: "foreign"})

    assert {:ok, leg} =
             LegSupervisor.start_outgoing(
               LegSupervisor,
               c.leg_id,
               managed.request,
               service(self(), []),
               c.media_admission,
               options ++ [usage_reporter: {Vxpipe.Gateway.TestUsageReporter, self()}]
             )

    assert {:error, :invalid_cleanup_binding} = OutgoingLeg.await(leg, 1_000)
    refute_received {:test_usage_observations, _}
    refute_received {:test_telephony_dial, _}
    assert Vxpipe.Gateway.CallCleanup.snapshot(managed.tracker).resources == %{}
  end

  test "malformed managed options are rejected before usage or media effects", c do
    managed = managed_room()

    options =
      managed_options(managed)
      |> Keyword.put(:cleanup_options, calls_options: [:malformed])
      |> Keyword.put(:usage_reporter, {Vxpipe.Gateway.TestUsageReporter, self()})

    assert {:ok, leg} =
             LegSupervisor.start_outgoing(
               LegSupervisor,
               c.leg_id,
               managed.request,
               service(self(), []),
               c.media_admission,
               options
             )

    assert {:error, :invalid_cleanup_options} = OutgoingLeg.await(leg, 1_000)
    refute_received {:test_usage_observations, _}
    refute_received {:test_telephony_dial, _}
    assert Vxpipe.Gateway.CallCleanup.snapshot(managed.tracker).resources == %{}
  end

  test "managed preparation failure cannot acknowledge until the unchanged final batch retries",
       c do
    managed = managed_room()
    allow_storage = start_supervised!({Agent, fn -> false end})
    observer = self()

    result = fn observation ->
      if observation.outcome == :failed and not Agent.get(allow_storage, & &1) do
        send(observer, {:rejected_final, observation})
        {:error, :unavailable}
      else
        {:ok, observation}
      end
    end

    assert {:ok, leg} =
             LegSupervisor.start_outgoing(
               LegSupervisor,
               c.leg_id,
               managed.request,
               service(self(), []),
               :missing_managed_media_server,
               managed_options(managed, result)
             )

    monitor = Process.monitor(leg)
    assert {:error, :media_admission_unavailable} = OutgoingLeg.await(leg, 1_000)
    assert_receive {:rejected_final, terminal}, 1_000
    assert :ok = stop_managed_room(managed)

    assert %{acknowledgement: :pending} =
             Map.fetch!(Vxpipe.Gateway.CallCleanup.snapshot(managed.tracker).resources, leg)

    Agent.update(allow_storage, fn _ -> true end)
    assert_receive {:stored_carrier_usage, ^terminal}, 1_000
    assert_receive {:DOWN, ^monitor, :process, ^leg, :normal}, 1_000
    refute_received {:test_telephony_dial, _}
    await_cleanup_complete(managed.tracker)
  end

  test "managed terminal usage cannot conceal lost command drainage", c do
    managed = managed_room()

    assert {:ok, leg} =
             start_managed_leg(
               c,
               managed,
               service(self(), api_key: "blocked:#{:erlang.pid_to_list(self())}")
             )

    assert_receive {:test_telephony_dial_pending, operation}, 1_000
    on_exit(fn -> Process.exit(operation, :kill) end)
    {:monitored_by, [watcher]} = Process.info(operation, :monitored_by)
    watcher_monitor = Process.monitor(watcher)
    Process.exit(watcher, :kill)
    assert_receive {:DOWN, ^watcher_monitor, :process, ^watcher, :killed}
    assert {:ok, :unknown} = OutgoingLeg.await(leg, 1_000)

    assert :ok =
             OutgoingLeg.dispatch(
               leg,
               %{outgoing_event(c.leg_id) | kind: :ended, end_reason: :hangup},
               1_000
             )

    assert :ok = stop_managed_room(managed)
    assert_receive {:stored_carrier_usage, %{outcome: :failed}}, 1_000
    send(leg, :retire)
    send(leg, :retire_unknown)
    assert {:ok, :unknown} = OutgoingLeg.await(leg, 1_000)

    assert %{acknowledgement: :pending} =
             Map.fetch!(Vxpipe.Gateway.CallCleanup.snapshot(managed.tracker).resources, leg)
  end

  test "managed transfer room loss retains pending dial until original carrier ends", c do
    managed = managed_room()

    assert {:ok, leg} =
             start_managed_leg(
               c,
               managed,
               service(self(), api_key: "blocked:#{:erlang.pid_to_list(self())}")
             )

    assert_receive {:test_telephony_dial_pending, worker}, 1_000
    on_exit(fn -> send(worker, :release_test_telephony_dial) end)
    monitor = Process.monitor(leg)
    assert :ok = stop_managed_room(managed)
    send(worker, :release_test_telephony_dial)

    assert_receive {:test_telephony_end_leg,
                    %EndLeg{leg: %{provider_call_control_id: "outbound-call-control"}}},
                   1_000

    assert :ok = OutgoingLeg.dispatch(leg, ended_event(:hangup), 1_000)
    assert_receive {:DOWN, ^monitor, :process, ^leg, :normal}, 1_000
    await_cleanup_complete(managed.tracker)
  end

  for accepted? <- [false, true] do
    test "a definitive caller-ID rejection after callback acceptance=#{accepted?} settles the managed leg once",
         c do
      managed = managed_room()

      assert {:ok, leg} =
               start_managed_leg(
                 c,
                 managed,
                 service(self(), api_key: "blocked:#{:erlang.pid_to_list(self())}")
               )

      monitor = Process.monitor(leg)
      assert_receive {:test_telephony_dial, _}, 1_000
      assert_receive {:test_telephony_dial_pending, worker}, 1_000

      if unquote(accepted?) do
        assert :ok = OutgoingLeg.dispatch(leg, outgoing_event(c.leg_id), 1_000)
        assert :ok = OutgoingLeg.await(leg, 1_000)
      end

      send(worker, :reject_test_caller_id)

      if unquote(accepted?) do
        assert :ok = OutgoingLeg.dispatch(leg, ended_event(:hangup), 1_000)
      else
        assert {:error, :caller_id_rejected} = OutgoingLeg.await(leg, 1_000)
      end

      assert :ok = stop_managed_room(managed)
      assert_receive {:DOWN, ^monitor, :process, ^leg, :normal}, 2_000
      await_cleanup_complete(managed.tracker)
      refute_received {:test_telephony_dial, _}
    end
  end

  test "managed dispatched error remains correlated beyond legacy retirement for authenticated end",
       c do
    managed = managed_room()

    assert {:ok, leg} =
             start_managed_leg(
               c,
               managed,
               service(self(), api_key: "reject:#{:erlang.pid_to_list(self())}")
             )

    monitor = Process.monitor(leg)
    assert {:ok, :unknown} = OutgoingLeg.await(leg, 1_000)
    assert :ok = stop_managed_room(managed)
    send(leg, :retire_unknown)
    send(leg, :retire)
    assert {:ok, :unknown} = OutgoingLeg.await(leg, 1_000)
    refute_received {:stored_carrier_usage, %{outcome: :failed}}
    assert :ok = OutgoingLeg.dispatch(leg, outgoing_event(c.leg_id), 1_000)
    assert_receive {:test_telephony_end_leg, _}, 1_000
    assert :ok = OutgoingLeg.dispatch(leg, ended_event(:hangup), 1_000)
    assert_receive {:DOWN, ^monitor, :process, ^leg, :normal}, 1_000
    await_cleanup_complete(managed.tracker)
    assert_received {:test_telephony_dial, _}
    refute_received {:test_telephony_dial, _}
  end

  test "managed tracker loss closes original carrier without recreating completion ownership",
       c do
    managed = managed_room()
    assert {:ok, leg} = start_managed_leg(c, managed, service(self(), []))
    assert :ok = OutgoingLeg.await(leg, 1_000)
    monitor = Process.monitor(leg)
    tracker_monitor = Process.monitor(managed.tracker)
    Process.exit(managed.tracker, :kill)
    assert_receive {:DOWN, ^tracker_monitor, :process, _, :killed}
    assert_receive {:test_telephony_end_leg, _}, 1_000
    assert :ok = OutgoingLeg.dispatch(leg, ended_event(:hangup), 1_000)
    assert {:ok, ^leg} = LegSupervisor.lookup_outgoing(c.leg_id)
    assert :ok = stop_managed_room(managed)
    assert_receive {:DOWN, ^monitor, :process, ^leg, :normal}, 1_000
    assert {:error, :not_found} = Vxpipe.Gateway.CallCleanupSupervisor.lookup(managed.binding)
  end

  for command <- [:dial, :end] do
    test "#{command} command installs the owner's completion monitor before carrier effects",
         context do
      kind = unquote(command)
      service = service(self(), [])

      service = %{
        service
        | adapter_options: Keyword.put(service.adapter_options, :probe_owner_monitors, self())
      }

      result = start_probe_command(kind, service, context.leg_id)

      observer =
        case result do
          {:ok, pid} -> pid
          {:ok, pid, _monitor} -> pid
        end

      assert_receive {:command_owner_monitors, ^kind, monitors}
      assert {:process, observer} in monitors
      assert {:ok, ^observer, monitor} = result
      assert_receive {:DOWN, ^monitor, :process, ^observer, :normal}
    end
  end

  for purpose <- [:initial, :transfer] do
    test "#{purpose} cancellation retains the owner until authenticated carrier termination",
         context do
      request = %{
        request()
        | purpose: unquote(purpose),
          room_owner: self(),
          attempt_id: make_ref()
      }

      assert {:ok, leg} =
               LegSupervisor.start_outgoing(
                 LegSupervisor,
                 context.leg_id,
                 request,
                 service(self(), []),
                 context.media_admission
               )

      assert :ok = OutgoingLeg.await(leg, 1_000)
      monitor = Process.monitor(leg)
      assert :ok = OutgoingLeg.disconnect(leg, 1_000)
      assert_receive {:test_telephony_end_leg, request}
      assert request.leg.provider_call_control_id == "outbound-call-control"
      assert :ok = OutgoingLeg.dispatch(leg, ended_event(:hangup), 1_000)
      assert_receive {:DOWN, ^monitor, :process, ^leg, :normal}, 1_000
    end
  end

  test "an adapter failure after dispatch cannot certify that no staff dial started", context do
    observer = self()

    registry =
      Vxpipe.Gateway.TestTelephonyServiceRepository.registry(
        enabled: true,
        services: [service_options(self(), api_key: "blocked:#{:erlang.pid_to_list(self())}")]
      )

    options = [
      leg_id: fn -> context.leg_id end,
      media_admission: context.media_admission,
      service_registry: registry
    ]

    start_supervised!(
      {Task,
       fn ->
         send(
           observer,
           {:transfer_result,
            OutgoingLegConnector.connect(options, %{request() | entry_attempt: make_ref()}, 2000)}
         )
       end}
    )

    assert_receive {:test_telephony_dial_pending, worker}, 1_000
    send(worker, :misleading_dial_error)
    assert_receive {:transfer_result, {:error, :outbound_connection_unavailable}}, 2000
  end

  test "a transfer connector timeout retains a pending dial for late cancellation", context do
    observer = self()

    registry =
      Vxpipe.Gateway.TestTelephonyServiceRepository.registry(
        enabled: true,
        services: [service_options(self(), api_key: "blocked:#{:erlang.pid_to_list(self())}")]
      )

    options = [
      leg_id: fn -> context.leg_id end,
      media_admission: context.media_admission,
      service_registry: registry
    ]

    start_supervised!(
      {Task,
       fn ->
         send(
           observer,
           {:transfer_result, OutgoingLegConnector.connect(options, request(), 100)}
         )
       end}
    )

    assert_receive {:test_telephony_dial_pending, worker}, 1_000
    on_exit(fn -> send(worker, :release_test_telephony_dial) end)
    assert_receive {:transfer_result, {:error, :outbound_connection_unavailable}}, 1_000
    assert {:ok, leg} = LegSupervisor.lookup_outgoing(context.leg_id)
    monitor = Process.monitor(leg)
    send(worker, :release_test_telephony_dial)
    assert_receive {:test_telephony_end_leg, %EndLeg{reason: :transfer_cancelled}}, 1_000
    assert :ok = OutgoingLeg.dispatch(leg, ended_event(:hangup), 1_000)
    assert_receive {:DOWN, ^monitor, :process, ^leg, :normal}, 1_000
    assert_receive {:test_telephony_dial, _}
    refute_receive {:test_telephony_dial, _}
  end

  test "outgoing end retries after its command supervisor recovers", context do
    leg = start_accepted_leg(context, service(self(), []))

    case :sys.get_state(leg).dial_worker do
      {worker, _} ->
        monitor = Process.monitor(worker)
        assert_receive {:DOWN, ^monitor, :process, ^worker, _}

      nil ->
        :ok
    end

    supervisor = Vxpipe.Gateway.Telephony.DialSupervisor
    assert :ok = Supervisor.terminate_child(Vxpipe.Gateway.Supervisor, supervisor)
    on_exit(fn -> Supervisor.restart_child(Vxpipe.Gateway.Supervisor, supervisor) end)
    result = OutgoingLeg.disconnect(leg, 1_000)
    assert {:ok, _} = Supervisor.restart_child(Vxpipe.Gateway.Supervisor, supervisor)
    assert :ok = result
    assert_receive {:test_telephony_end_leg, request}, 1_000
    assert request.leg.provider_call_control_id == "outbound-call-control"
    assert :ok = OutgoingLeg.dispatch(leg, ended_event(:hangup), 1_000)
  end

  for outcome <- [:reject_test_telephony_end, :unknown_test_telephony_end] do
    test "#{outcome} retries the original outgoing control without overlapping commands",
         context do
      leg =
        start_accepted_leg(
          context,
          service(self(), api_key: "blocked-end:#{:erlang.pid_to_list(self())}")
        )

      assert :ok = OutgoingLeg.disconnect(leg, 1_000)
      assert_receive {:test_telephony_end_leg, first_request}
      assert_receive {:test_telephony_end_pending, first}
      on_exit(fn -> send(first, :accept_test_telephony_end) end)
      refute_receive {:test_telephony_end_pending, _}, 300
      first_monitor = Process.monitor(first)
      send(first, unquote(outcome))
      assert_receive {:DOWN, ^first_monitor, :process, ^first, :normal}
      assert_receive {:test_telephony_end_pending, second}, 1_000
      on_exit(fn -> send(second, :accept_test_telephony_end) end)
      assert_receive {:test_telephony_end_leg, second_request}
      assert second_request == first_request
      send(second, :accept_test_telephony_end)
      refute_receive {:test_telephony_end_pending, _}, 600
      assert :ok = OutgoingLeg.dispatch(leg, ended_event(:hangup), 1_000)
    end
  end

  test "authenticated outgoing end cancels retries while the managed owner awaits room closure",
       c do
    managed = managed_room()

    assert {:ok, leg} =
             start_managed_leg(
               c,
               managed,
               service(self(), api_key: "blocked-end:#{:erlang.pid_to_list(self())}")
             )

    assert :ok = OutgoingLeg.await(leg, 1_000)
    monitor = Process.monitor(leg)
    assert :ok = OutgoingLeg.disconnect(leg, 1_000)
    assert_receive {:test_telephony_end_pending, first}
    on_exit(fn -> send(first, :accept_test_telephony_end) end)
    {observer, _} = :sys.get_state(leg).end_worker
    observer_monitor = Process.monitor(observer)
    send(first, :reject_test_telephony_end)
    assert_receive {:DOWN, ^observer_monitor, :process, ^observer, :normal}
    _ = :sys.get_state(leg)
    assert :ok = OutgoingLeg.dispatch(leg, ended_event(:hangup), 1_000)
    refute_receive {:test_telephony_end_pending, _}, 600
    refute_receive {:DOWN, ^monitor, :process, ^leg, _}, 0
    assert :ok = stop_managed_room(managed)
    assert_receive {:DOWN, ^monitor, :process, ^leg, :normal}, 1_000
  end

  test "abnormal outgoing end observer loss suppresses late-answer command overlap", context do
    leg =
      start_accepted_leg(
        context,
        service(self(), api_key: "blocked-end:#{:erlang.pid_to_list(self())}")
      )

    assert :ok = OutgoingLeg.disconnect(leg, 1_000)
    assert_receive {:test_telephony_end_pending, operation}
    on_exit(fn -> Process.exit(operation, :kill) end)
    {watcher, _} = :sys.get_state(leg).end_worker
    monitor = Process.monitor(watcher)
    Process.exit(watcher, :kill)
    assert_receive {:DOWN, ^monitor, :process, ^watcher, :killed}
    assert :ok = OutgoingLeg.dispatch(leg, lifecycle_event(:answered, []), 1_000)
    assert :ok = OutgoingLeg.disconnect(leg, 1_000)
    refute_receive {:test_telephony_end_pending, _}, 600
    assert :ok = OutgoingLeg.dispatch(leg, ended_event(:hangup), 1_000)
  end

  test "late answer queues cleanup after the in-flight end and owner waits for its worker",
       context do
    leg =
      start_accepted_leg(
        context,
        service(self(), api_key: "blocked-end:#{:erlang.pid_to_list(self())}")
      )

    monitor = Process.monitor(leg)
    assert :ok = OutgoingLeg.disconnect(leg, 1_000)
    assert_receive {:test_telephony_end_pending, first}
    on_exit(fn -> send(first, :reject_test_telephony_end) end)
    assert :ok = OutgoingLeg.dispatch(leg, lifecycle_event(:answered, []), 1_000)
    send(first, :reject_test_telephony_end)
    assert_receive {:test_telephony_end_pending, second}
    on_exit(fn -> send(second, :accept_test_telephony_end) end)
    second_monitor = Process.monitor(second)
    assert :ok = OutgoingLeg.dispatch(leg, ended_event(:hangup), 1_000)
    assert {:ok, ^leg} = LegSupervisor.lookup_outgoing(context.leg_id)
    send(second, :accept_test_telephony_end)
    assert_receive {:DOWN, ^second_monitor, :process, ^second, :normal}
    assert_receive {:DOWN, ^monitor, :process, ^leg, :normal}
  end

  test "carrier termination while dial is pending drains that command before owner retirement",
       context do
    assert {:ok, leg} =
             LegSupervisor.start_outgoing(
               LegSupervisor,
               context.leg_id,
               request(),
               service(self(), api_key: "blocked:#{:erlang.pid_to_list(self())}"),
               context.media_admission
             )

    assert_receive {:test_telephony_dial_pending, worker}
    on_exit(fn -> send(worker, :release_test_telephony_dial) end)
    monitor = Process.monitor(leg)
    event = %{outgoing_event(context.leg_id) | kind: :ended, end_reason: :hangup}
    assert :ok = OutgoingLeg.dispatch(leg, event, 1_000)
    assert {:ok, ^leg} = LegSupervisor.lookup_outgoing(context.leg_id)
    send(worker, :release_test_telephony_dial)
    assert_receive {:DOWN, ^monitor, :process, ^leg, :normal}
    refute_receive {:test_telephony_end_leg, _}
  end

  test "an abnormal command observer death cannot prove its blocked operation drained", context do
    assert {:ok, leg} =
             LegSupervisor.start_outgoing(
               LegSupervisor,
               context.leg_id,
               request(),
               service(self(), api_key: "blocked:#{:erlang.pid_to_list(self())}"),
               context.media_admission
             )

    assert_receive {:test_telephony_dial_pending, operation}
    on_exit(fn -> Process.exit(operation, :kill) end)
    {watcher, _} = :sys.get_state(leg).dial_worker
    watcher_monitor = Process.monitor(watcher)
    Process.exit(watcher, :kill)
    assert_receive {:DOWN, ^watcher_monitor, :process, ^watcher, :killed}
    assert {:ok, :unknown} = OutgoingLeg.await(leg, 1_000)
    event = %{outgoing_event(context.leg_id) | kind: :ended, end_reason: :hangup}
    assert :ok = OutgoingLeg.dispatch(leg, event, 1_000)
    assert {:ok, ^leg} = LegSupervisor.lookup_outgoing(context.leg_id)
    assert :ok = OutgoingLeg.disconnect(leg, 1_000)
  end

  test "unknown retirement waits for a pending command and is retained until it drains",
       context do
    assert {:ok, leg} =
             LegSupervisor.start_outgoing(
               LegSupervisor,
               context.leg_id,
               request(),
               service(self(), api_key: "blocked:#{:erlang.pid_to_list(self())}"),
               context.media_admission
             )

    assert_receive {:test_telephony_dial_pending, operation}
    on_exit(fn -> send(operation, :release_test_telephony_dial_unknown) end)
    monitor = Process.monitor(leg)
    assert :ok = OutgoingLeg.disconnect(leg, 1_000)
    # Deliver the owner's retention-deadline event while the command remains in flight.
    send(leg, :retire_unknown)
    _ = :sys.get_state(leg)
    send(operation, :release_test_telephony_dial_unknown)
    assert_receive {:DOWN, ^monitor, :process, ^leg, :normal}, 1_000
    refute_receive {:test_telephony_end_leg, _}
  end

  test "late callback cannot replace the original control identity retained from submission",
       context do
    assert {:ok, leg} =
             LegSupervisor.start_outgoing(
               LegSupervisor,
               context.leg_id,
               request(),
               service(self(), api_key: "control-only:#{:erlang.pid_to_list(self())}"),
               context.media_admission
             )

    assert {:ok, :unknown} = OutgoingLeg.await(leg, 1_000)
    assert :ok = OutgoingLeg.disconnect(leg, 1_000)

    assert_receive {:test_telephony_end_leg,
                    %EndLeg{leg: %{provider_call_control_id: "outbound-call-control"}}}

    wrong = %{outgoing_event(context.leg_id) | provider_call_control_id: "another-control"}
    assert {:error, :telephony_leg_mismatch} = OutgoingLeg.dispatch(leg, wrong, 1_000)
    monitor = Process.monitor(leg)
    ended = %{outgoing_event(context.leg_id) | kind: :ended, end_reason: :hangup}
    assert :ok = OutgoingLeg.dispatch(leg, ended, 1_000)
    assert_receive {:DOWN, ^monitor, :process, ^leg, :normal}
  end

  test "an initial submission timeout preserves its owner for late acceptance and cleanup",
       context do
    observer = self()

    registry =
      Vxpipe.Gateway.TestTelephonyServiceRepository.registry(
        enabled: true,
        services: [service_options(self(), api_key: "blocked:#{:erlang.pid_to_list(self())}")]
      )

    options = [
      leg_id: fn -> context.leg_id end,
      media_admission: context.media_admission,
      service_registry: registry
    ]

    request = %{request() | purpose: :initial, room_owner: self(), attempt_id: make_ref()}

    start_supervised!(
      {Task,
       fn ->
         send(
           observer,
           {:initial_submission_result, OutgoingLegConnector.connect(options, request, 100)}
         )
       end}
    )

    assert_receive {:test_telephony_dial_pending, leg}, 1_000
    monitor = Process.monitor(leg)
    assert_receive {:initial_submission_result, {:ok, reference, :unknown}}, 1_000
    assert :ok = OutgoingLegConnector.disconnect(options, reference)
    refute_receive {:DOWN, ^monitor, :process, ^leg, _}, 20
    send(leg, :release_test_telephony_dial)
    assert_receive {:test_telephony_end_leg, %EndLeg{reason: :call_cancelled}}, 1_000
    assert_receive {:DOWN, ^monitor, :process, ^leg, :normal}, 1_000
    assert_receive {:test_telephony_dial, _}
    refute_receive {:test_telephony_dial, _}, 20
  end

  test "an initial leg without structural room ownership is rejected before dial", context do
    request = %{request() | purpose: :initial}

    assert {:ok, leg} =
             LegSupervisor.start_outgoing(
               LegSupervisor,
               context.leg_id,
               request,
               service(self(), []),
               context.media_admission
             )

    assert {:error, :invalid_outbound_telephony_request} = OutgoingLeg.await(leg, 1_000)
    refute_receive {:test_telephony_dial, _}, 20
  end

  test "an initial leg reports only matching authenticated outcomes to its exact room attempt",
       context do
    request = %{request() | purpose: :initial, room_owner: self(), attempt_id: make_ref()}
    service = service(self(), [])

    assert {:ok, leg} =
             LegSupervisor.start_outgoing(
               LegSupervisor,
               context.leg_id,
               request,
               service,
               context.media_admission
             )

    assert :ok = OutgoingLeg.await(leg, 1_000)
    token = request.attempt_id
    mismatch = %{ended_event(:busy) | provider_call_control_id: "other"}
    assert {:error, :telephony_leg_mismatch} = OutgoingLeg.dispatch(leg, mismatch, 1_000)
    refute_receive {:vxpipe_outbound_leg, ^token, _, _}, 20
    assert :ok = OutgoingLeg.dispatch(leg, ended_event(:busy), 1_000)
    assert_receive {:vxpipe_outbound_leg, ^token, ^leg, {:ended, :busy}}, 1_000
    refute_receive {:vxpipe_outbound_leg, ^token, _, _}, 20
  end

  test "an initial leg reports an answer without media or transfer acceptance", context do
    request = %{request() | purpose: :initial, room_owner: self(), attempt_id: make_ref()}

    assert {:ok, leg} =
             LegSupervisor.start_outgoing(
               LegSupervisor,
               context.leg_id,
               request,
               service(self(), []),
               context.media_admission
             )

    assert :ok = OutgoingLeg.await(leg, 1_000)
    token = request.attempt_id
    event = lifecycle_event(:answered, [])
    assert :ok = OutgoingLeg.dispatch(leg, event, 1_000)
    assert_receive {:vxpipe_outbound_leg, ^token, ^leg, :answered}, 1_000
    assert :ok = OutgoingLeg.dispatch(leg, event, 1_000)
    refute_receive {:vxpipe_outbound_leg, ^token, _, :answered}, 20
  end

  test "the initial connector preserves an unknown submission result", context do
    registry =
      Vxpipe.Gateway.TestTelephonyServiceRepository.registry(
        enabled: true,
        services: [service_options(self(), api_key: "unknown:#{:erlang.pid_to_list(self())}")]
      )

    options = [
      leg_id: fn -> context.leg_id end,
      media_admission: context.media_admission,
      service_registry: registry
    ]

    request = %{request() | purpose: :initial, room_owner: self(), attempt_id: make_ref()}

    assert {:ok, %OutgoingLegReference{}, :unknown} =
             OutgoingLegConnector.connect(options, request, 1_000)

    assert_receive {:test_telephony_dial, _}
    refute_receive {:test_telephony_dial, _}, 20
  end

  for {purpose, reason} <- [initial: :call_cancelled, transfer: :transfer_cancelled] do
    test "room loss while ringing hangs up the exact #{purpose} leg once", context do
      room = start_supervised!({Task, fn -> receive do: (:stop -> :ok) end})

      request = %{
        request()
        | purpose: unquote(purpose),
          room_owner: room,
          attempt_id: make_ref(),
          entry_attempt: if(unquote(purpose) == :transfer, do: make_ref())
      }

      assert {:ok, leg} =
               LegSupervisor.start_outgoing(
                 LegSupervisor,
                 context.leg_id,
                 request,
                 service(self(), []),
                 context.media_admission
               )

      assert :ok = OutgoingLeg.await(leg, 1_000)
      monitor = Process.monitor(leg)
      send(room, :stop)
      leg_id = context.leg_id

      assert_receive {:test_telephony_end_leg,
                      %EndLeg{
                        reason: unquote(reason),
                        leg: %{leg_id: ^leg_id, provider_call_control_id: "outbound-call-control"}
                      }},
                     1_000

      assert :ok = OutgoingLeg.dispatch(leg, ended_event(:hangup), 1_000)
      assert_receive {:DOWN, ^monitor, :process, ^leg, :normal}, 1_000
      refute_receive {:test_telephony_end_leg, _}, 20
    end
  end

  test "a late identity after abandoned unknown submission is cancelled without another dial",
       context do
    request = %{request() | purpose: :initial, room_owner: self(), attempt_id: make_ref()}

    assert {:ok, leg} =
             LegSupervisor.start_outgoing(
               LegSupervisor,
               context.leg_id,
               request,
               service(self(), api_key: "unknown:#{:erlang.pid_to_list(self())}"),
               context.media_admission
             )

    assert {:ok, :unknown} = OutgoingLeg.await(leg, 1_000)
    assert :ok = OutgoingLeg.disconnect(leg, 1_000)
    monitor = Process.monitor(leg)
    assert :ok = OutgoingLeg.dispatch(leg, outgoing_event(context.leg_id), 1_000)
    assert_receive {:test_telephony_end_leg, %EndLeg{reason: :call_cancelled}}, 1_000
    assert :ok = OutgoingLeg.dispatch(leg, ended_event(:hangup), 1_000)
    assert_receive {:DOWN, ^monitor, :process, ^leg, :normal}, 1_000
    assert_receive {:test_telephony_dial, _}
    refute_receive {:test_telephony_dial, _}, 20
  end

  test "submits one dial and binds accepted provider identity to the exact leg", context do
    service = service(self(), answering_machine_detection: :detect)
    request = request()

    assert {:ok, leg} =
             LegSupervisor.start_outgoing(
               LegSupervisor,
               context.leg_id,
               request,
               service,
               context.media_admission
             )

    assert {:ok, ^leg} =
             LegSupervisor.start_outgoing(
               LegSupervisor,
               context.leg_id,
               request,
               service,
               context.media_admission
             )

    assert :ok = OutgoingLeg.await(leg, 1_000)

    assert_receive {:test_telephony_dial, dial}
    refute_receive {:test_telephony_dial, _duplicate}

    assert dial.leg_id == context.leg_id
    assert dial.from == "+15550001000"
    assert dial.to == "+15550001001"
    assert dial.answering_machine_detection == :detect

    assert dial.callback_url ==
             "https://voice.example.test/voice/webhooks/tenants/tenantkey1234567/telnyx"

    assert {:ok, binding} = consume_media(context.media_admission, dial.media_url, service)
    assert binding.leg == leg
    assert binding.client_state_leg_id == context.leg_id
    assert binding.tenant_id == request.tenant_id
    assert binding.call_id == request.call_id
    assert binding.room_id == request.room_id
    assert binding.incarnation_id == request.incarnation_id
    assert binding.participant_id == request.participant_id
    assert binding.provider_call_control_id == "outbound-call-control"
    assert binding.provider_call_leg_id == "outbound-call-leg"
    assert binding.provider_call_session_id == "outbound-call-session"
  end

  test "only a confirmed carrier end releases an Entry attempt", context do
    token = make_ref()
    request = %{request() | entry_attempt: token, room_owner: self()}

    assert {:ok, leg} =
             LegSupervisor.start_outgoing(
               LegSupervisor,
               context.leg_id,
               request,
               service(self(), []),
               context.media_admission
             )

    assert :ok = OutgoingLeg.await(leg, 1000)
    assert :ok = OutgoingLeg.disconnect(leg, 1000)
    refute_received {:vxpipe_staff_released, _, _, _}
    assert :ok = OutgoingLeg.dispatch(leg, lifecycle_event(:ended, end_reason: :busy), 1000)
    assert_receive {:vxpipe_staff_released, ^token, ^leg, :busy}
  end

  for {outcome, reason} <- [
        expiry: :no_answer,
        decline: :rejected,
        cancelled: :hangup,
        cancelled_unavailable: :failed,
        failed: :failed,
        unavailable: :connection_failed
      ] do
    test "staff release reports #{outcome} only after carrier confirmation", context do
      token = make_ref()
      request = %{request() | entry_attempt: token, room_owner: self(), ring_timeout_ms: 5000}

      assert {:ok, leg} =
               LegSupervisor.start_outgoing(
                 LegSupervisor,
                 context.leg_id,
                 request,
                 service(self(), []),
                 context.media_admission
               )

      assert :ok = OutgoingLeg.await(leg, 1000)

      if unquote(outcome) in [:cancelled, :cancelled_unavailable],
        do: OutgoingLeg.disconnect(leg, 1000)

      if unquote(outcome) in [:expiry, :cancelled, :cancelled_unavailable] do
        send(leg, :staff_ring_elapsed)
        assert_receive {:test_telephony_end_leg, _}, 1000
      end

      refute_received {:vxpipe_staff_released, _, _, _}

      event =
        lifecycle_event(:ended,
          end_reason:
            if(unquote(outcome) in [:failed, :unavailable, :cancelled_unavailable],
              do: :failed,
              else: :hangup
            ),
          callee_declined?: unquote(outcome) == :decline,
          connection_failed?: unquote(outcome) in [:unavailable, :cancelled_unavailable]
        )

      assert :ok = OutgoingLeg.dispatch(leg, event, 1000)
      assert_receive {:vxpipe_staff_released, ^token, ^leg, unquote(reason)}
    end
  end

  test "a verified answer keeps its receipt time if processing crosses expiry" do
    timer = Process.send_after(self(), :staff_ring_elapsed, 5000)
    state = %{staff_ring: {5000, timer}, monotonic_clock: fn -> 5001 end}
    assert %{staff_ring: nil} = Vxpipe.Gateway.Telephony.StaffRing.answer(state, 4999)
  end

  test "a transfer that expires during dial preparation never submits", context do
    clock = start_supervised!({Agent, fn -> 0 end})
    request = %{request() | ring_timeout_ms: 5000}

    assert {:ok, leg} =
             LegSupervisor.start_outgoing(
               LegSupervisor,
               context.leg_id,
               request,
               service(self(), []),
               context.media_admission,
               deadline_ms: 10,
               monotonic_clock: fn -> Agent.get_and_update(clock, fn t -> {t, t + 10} end) end
             )

    assert {:error, _} = OutgoingLeg.await(leg, 1000)
  end

  test "timed staff holds early media until answer and releases the leg if attachment fails",
       context do
    {leg, clock} = timed_staff(context)
    started = lifecycle_event(:media_started, stream_id: "early")
    assert :ok = OutgoingLeg.dispatch(leg, started, 1000)

    assert {:error, :media_session_not_found} =
             Vxpipe.Gateway.Telephony.MediaSupervisor.snapshot(context.leg_id)

    Agent.update(clock, fn _ -> 4999 end)
    assert {:error, _} = OutgoingLeg.dispatch(leg, lifecycle_event(:answered, []), 1000)
    assert_receive {:test_telephony_end_leg, %EndLeg{reason: :transfer_cancelled}}, 1000
  end

  test "a timely staff answer stops ringing before media", context do
    {leg, clock} = timed_staff(context)
    assert :ok = OutgoingLeg.dispatch(leg, lifecycle_event(:answered, []), 1000)
    assert is_nil(:sys.get_state(leg).staff_ring)
    Agent.update(clock, fn _ -> 5000 end)
    send(leg, :staff_ring_elapsed)
    assert is_nil(:sys.get_state(leg).cancel_reason)
  end

  test "a staff answer at the deadline loses even before timer delivery", context do
    {leg, clock} = timed_staff(context)

    assert :ok =
             OutgoingLeg.dispatch(leg, lifecycle_event(:media_started, stream_id: "early"), 1000)

    Agent.update(clock, fn _ -> 5000 end)
    assert :ok = OutgoingLeg.dispatch(leg, lifecycle_event(:answered, []), 1000)
    assert_receive {:test_telephony_end_leg, %EndLeg{reason: :transfer_cancelled}}, 1000
    assert :sys.get_state(leg).cancel_reason == :transfer_cancelled
    assert is_nil(:sys.get_state(leg).pending_media)

    assert {:error, :media_session_not_found} =
             Vxpipe.Gateway.Telephony.MediaSupervisor.snapshot(context.leg_id)
  end

  defp timed_staff(context) do
    clock = start_supervised!({Agent, fn -> 0 end})
    request = %{request() | ring_timeout_ms: 5000}

    assert {:ok, leg} =
             LegSupervisor.start_outgoing(
               LegSupervisor,
               context.leg_id,
               request,
               service(self(), []),
               context.media_admission,
               monotonic_clock: fn -> Agent.get(clock, & &1) end
             )

    assert :ok = OutgoingLeg.await(leg, 1000)
    {leg, clock}
  end

  test "configured initial machine detection holds media and reports machine before a definitive answer",
       context do
    request = %{request() | purpose: :initial, room_owner: self(), attempt_id: make_ref()}

    assert {:ok, leg} =
             LegSupervisor.start_outgoing(
               LegSupervisor,
               context.leg_id,
               request,
               service(self(), answering_machine_detection: :detect),
               context.media_admission
             )

    assert :ok = OutgoingLeg.await(leg, 1_000)
    token = request.attempt_id
    assert :ok = OutgoingLeg.dispatch(leg, lifecycle_event(:answered, []), 1_000)
    assert_receive {:vxpipe_outbound_leg, ^token, ^leg, :connected}, 1_000
    refute_receive {:vxpipe_outbound_leg, ^token, _, :answered}, 20
    started = lifecycle_event(:media_started, stream_id: "stream-machine")
    assert :ok = OutgoingLeg.dispatch(leg, started, 1_000)

    assert {:error, :media_session_not_found} =
             Vxpipe.Gateway.Telephony.MediaSupervisor.snapshot(context.leg_id)

    assert :ok = OutgoingLeg.dispatch(leg, answering_machine_event(:machine), 1_000)
    assert_receive {:vxpipe_outbound_leg, ^token, ^leg, {:ended, :machine}}, 1_000
    assert_receive {:test_telephony_end_leg, %EndLeg{reason: :answering_machine}}, 1_000
    refute_receive {:vxpipe_outbound_leg, ^token, _, :answered}, 20
  end

  test "unknown initial machine detection permits an answered call without claiming human proof",
       context do
    request = %{request() | purpose: :initial, room_owner: self(), attempt_id: make_ref()}

    assert {:ok, leg} =
             LegSupervisor.start_outgoing(
               LegSupervisor,
               context.leg_id,
               request,
               service(self(), answering_machine_detection: :detect),
               context.media_admission
             )

    assert :ok = OutgoingLeg.await(leg, 1_000)
    token = request.attempt_id
    assert :ok = OutgoingLeg.dispatch(leg, lifecycle_event(:answered, []), 1_000)
    assert_receive {:vxpipe_outbound_leg, ^token, ^leg, :connected}, 1_000
    assert :ok = OutgoingLeg.dispatch(leg, answering_machine_event(:unknown), 1_000)
    assert_receive {:vxpipe_outbound_leg, ^token, ^leg, :answered}, 1_000
  end

  test "a SIP room delivers the agent opening to the negotiated RTP port", c do
    alias Vxpipe.Gateway.Telephony.SIP.SDP
    alias Sipper.Message
    ip = {127, 0, 0, 1}
    {:ok, socket} = :gen_udp.open(0, [:binary, ip: ip, active: false])
    {:ok, peer} = :inet.port(socket)
    {:ok, media} = :gen_udp.open(0, [:binary, ip: ip, active: false])
    {:ok, remote} = :inet.port(media)
    options = service_options(self(), connection_type: "sip", public_base_url: nil)

    config = %{
      "tenant" => "tenantkey1234567",
      "service" => "telnyx-primary",
      "trunk" => "voice-application-1",
      "domain" => "127.0.0.1",
      "bind" => ["127.0.0.1", 25060],
      "peers" => [["127.0.0.1", peer]],
      "numbers" => ["+15550001000"],
      "media_ip" => "127.0.0.1",
      "media_ports" => [28000, 28019],
      "remote_media_ips" => ["127.0.0.1"],
      "remote_media_ports" => [1024, 65535]
    }

    observer = self()
    probes = :atomics.new(1, [])

    available = fn ->
      attempt = :atomics.add_get(probes, 1, 1)
      send(observer, {:sip_repository, attempt})
      attempt > 1
    end

    settings = [
      http: [
        enabled: false,
        telephony: Vxpipe.Gateway.TestTelephonyServiceRepository.options([options], available)
      ],
      sip_trunks: [config]
    ]

    specs = Vxpipe.Gateway.Application.child_specs(settings)

    assert [spec] =
             Enum.filter(specs, &match?(%{id: {Vxpipe.Gateway.Telephony.SIP.Trunk, _, _}}, &1))

    listener = start_supervised!(spec)
    assert_receive {:sip_repository, 1}, 1000
    alias Vxpipe.Gateway.Telephony.SIP.Trunk
    assert {:error, :unavailable} = Trunk.port(listener)
    assert {:ok, free} = :gen_udp.open(25060, ip: ip)
    :gen_udp.close(free)
    {:ok, candidate} = ConfiguredService.new(Keyword.put(options, :connection_type, :sip))
    assert {:error, :sip_trunk_unavailable} = Trunk.dial(candidate.adapter_options, nil)
    assert_receive {:sip_repository, 2}, 3000
    assert 25060 == Vxpipe.Gateway.Telephony.SIP.Trunk.port(listener)

    assert_raise ArgumentError, fn ->
      Vxpipe.Gateway.Application.child_specs(Keyword.put(settings, :sip_trunks, [config, config]))
    end

    assert_raise ArgumentError, fn ->
      Vxpipe.Gateway.Application.child_specs(
        Keyword.put(settings, :sip_trunks, [%{config | "media_ports" => [0, 65535]}])
      )
    end

    {plan, room} =
      initial_room(%{c | media_admission: :forbidden}, options, %{mode: "fixed", text: "E"})

    assert {:ok, {^ip, port, raw}} = :gen_udp.recv(socket, 0, 3000)
    assert %{method: "INVITE"} = invite = Message.parse!(raw)

    response =
      Message.response(invite, 200, "OK")
      |> Message.put("To", Message.get(invite, "To") <> ";tag=peer")
      |> Message.put("Contact", "<sip:peer@127.0.0.1:#{peer}>")
      |> Message.set_body(SDP.description(ip, remote, 101), "application/sdp")

    :ok = :gen_udp.send(socket, ip, port, Message.encode(response))
    assert {:ok, {^ip, _, ack}} = :gen_udp.recv(socket, 0, 2000)
    assert %{method: "ACK"} = Message.parse!(ack)
    assert :ok = Vxpipe.CallEngine.TestCallStartup.await_open(plan)
    assert {:ok, {^ip, _, audio}} = :gen_udp.recv(media, 0, 4000)
    assert {:ok, %{payload_type: 0, payload: <<_::1280>>}} = ExRTP.Packet.decode(audio)

    assert {:ok, %{attachment: %{admission: :main}}} =
             Vxpipe.Gateway.Telephony.MediaSupervisor.snapshot(c.leg_id)

    assert :ok = Vxpipe.CallEngine.hangup_call(plan.tenant_id, room.room_id, room.incarnation_id)
    assert {:ok, {^ip, _, raw_bye}} = :gen_udp.recv(socket, 0, 3000)
    assert %{method: "BYE"} = bye = Message.parse!(raw_bye)
    :ok = :gen_udp.send(socket, ip, port, Message.encode(Message.response(bye, 200, "OK")))
  end

  test "direct outgoing room sends its opening and receives a peer frame", c do
    alias Vxpipe.Gateway.{MemoryPeer, Telephony.MediaSupervisor}
    peer = start_supervised!({MemoryPeer, self()})
    options = service_options(peer, connection_type: "memory", public_base_url: nil)

    {plan, _room} =
      initial_room(%{c | media_admission: :forbidden}, options, %{mode: "fixed", text: "E"})

    assert_receive {:memory_dial, _}, 2_000
    assert_receive {:attached, binding}, 2_000
    assert :ok = MemoryPeer.dispatch(peer, direct_event(lifecycle_event(:answered, [])))
    start = direct_event(lifecycle_event(:media_started, stream_id: "direct"))
    assert :ok = MemoryPeer.dispatch(peer, start)
    assert_receive {:memory_audio, %{payload: audio}}, 4_000
    assert byte_size(audio) > 0
    assert :ok = Vxpipe.CallEngine.TestCallStartup.await_open(plan)
    assert {:ok, %{attachment: %{admission: :main}}} = MediaSupervisor.snapshot(c.leg_id)
    encoder = Membrane.Opus.Encoder.Native.create(16_000, 1, 2_048, -1_000, 3_001)

    assert {:ok, payload} =
             Membrane.Opus.Encoder.Native.encode_packet(
               encoder,
               :binary.copy(<<0::16>>, 320),
               320
             )

    packet = %Vxpipe.CallEngine.Telephony.MediaPacket{
      payload: payload,
      codec: :opus,
      sample_rate: 16_000,
      channels: 1,
      sequence_number: 1,
      timestamp: 0
    }

    assert :ok =
             MemoryPeer.dispatch(peer, %{start | kind: :media, media: packet, sequence_number: 1})

    monitor = Process.monitor(binding.leg)
    assert :ok = MemoryPeer.dispatch(peer, direct_event(ended_event(:hangup)))
    assert_receive {:DOWN, ^monitor, :process, _, :normal}, 2_000
  end

  defp initial_room(context, options, opening) do
    alias Vxpipe.CallEngine
    alias Vxpipe.CallEngine.{FlowDefinition, CallInvocation, FlowDefinitionCompiler}
    id = System.unique_integer([:positive, :monotonic])

    assert {:ok, spec} =
             FlowDefinition.new(
               %{
                 schema_version: FlowDefinition.schema_version(),
                 outgoing_call: %{
                   callee: "customer",
                   handled_by: "assistant",
                   ring_timeout_ms: 5_000
                 },
                 defaults: %{
                   model_type: "llm",
                   capabilities: %{
                     speech_to_text: %{provider: "morse", model: "morse"},
                     model_inference: %{provider: "fixture", model: "google:test-model"},
                     text_to_speech: %{provider: "morse", model: "morse"}
                   }
                 },
                 wait_sounds: nil,
                 call_variables: %{sections: %{}},
                 participants: %{
                   "customer" => %{
                     type: "human",
                     connection: %{
                       service: "telnyx-primary",
                       mode: "dial",
                       number: "+15550001001"
                     }
                   },
                   "assistant" => %{
                     type: "agent",
                     prompt: "Help.",
                     first_message: opening,
                     tools: %{},
                     transfers: []
                   }
                 },
                 limits: %{max_duration_ms: 60_000}
               },
               resource_id: "initial-media",
               revision: 1
             )

    assert {:ok, invocation} =
             CallInvocation.new(
               %{
                 flow: %{id: "initial-media", revision: 1},
                 transport: %{type: "telephony"},
                 initial_variables: %{}
               },
               tenant_id: "tenantkey1234567",
               actor_id: "actor-initial",
               call_id: "call-initial-#{id}",
               room_id: "room-initial-#{id}"
             )

    assert {:ok, plan} = FlowDefinitionCompiler.compile(spec, invocation, %{host_tools: %{}})

    registry =
      Vxpipe.Gateway.TestTelephonyServiceRepository.registry(
        enabled: true,
        services: [options]
      )

    plan = Vxpipe.Gateway.TestTelephonyServiceRepository.pin_plan(plan, options)

    plan = %{
      plan
      | participants:
          Map.new(plan.participants, fn
            {key, %{connection: %{mode: :dial}} = participant} ->
              {key, %{participant | outbound_from: "+15550001000"}}

            other ->
              other
          end)
    }

    assert {:ok, room} =
             Vxpipe.CallEngine.TestCallStartup.start_call_raw(plan,
               outbound_leg_connector:
                 {OutgoingLegConnector,
                  [
                    leg_id: fn -> context.leg_id end,
                    media_admission: context.media_admission,
                    service_registry: registry
                  ]}
             )

    {plan, room}
  end

  test "initial media joins the outgoing callee and forwards only matching stream DTMF",
       context do
    alias Vxpipe.CallEngine
    alias Vxpipe.Gateway.{TestTelephonySocket, Telephony.MediaSupervisor}
    {plan, room} = initial_room(context, service_options(self()), %{mode: "wait_for_input"})
    assert_receive {:test_telephony_dial, dial}, 2_000
    assert {:ok, leg} = LegSupervisor.lookup_outgoing(context.leg_id)
    assert :ok = OutgoingLeg.await(leg, 1_000)

    assert {:ok, binding} =
             consume_media(context.media_admission, dial.media_url, service(self(), []))

    socket = start_supervised!({TestTelephonySocket, observer: self()})
    assert :ok = TestTelephonySocket.bind_readiness(socket, binding, "stream-initial")

    started = %Event{
      kind: :media_started,
      provider: :telnyx,
      provider_connection_id: binding.provider_connection_id,
      provider_call_control_id: binding.provider_call_control_id,
      provider_call_leg_id: binding.provider_call_leg_id,
      provider_call_session_id: binding.provider_call_session_id,
      stream_id: "stream-initial"
    }

    assert :ok =
             TestTelephonySocket.run(socket, fn -> OutgoingLeg.dispatch(leg, started, 2_000) end)

    assert :ok = CallEngine.TestCallStartup.await_open(plan)
    assert {:ok, snapshot} = MediaSupervisor.snapshot(context.leg_id)
    assert binding.incarnation_id == room.incarnation_id
    assert snapshot.attachment.admission == :main
    assert snapshot.attachment.transfer_attempt_id == nil
    assert :ok = Vxpipe.Gateway.TestKeypadObserver.install(plan)
    callee_id = Map.fetch!(plan.participants, "customer").participant_id
    webhook = lifecycle_event(:dtmf, digit: "2", provider_event_id: "webhook-copy")
    stream = %{webhook | stream_id: started.stream_id, provider_event_id: "stream-initial:2"}

    dispatch = fn event ->
      TestTelephonySocket.run(socket, fn -> OutgoingLeg.dispatch(leg, event, 1_000) end)
    end

    assert :ok = dispatch.(webhook)

    assert {:error, :telephony_leg_mismatch} =
             dispatch.(%{stream | provider_call_leg_id: "another-leg"})

    refute_received {:keypad_input, _}
    assert :ok = dispatch.(stream)

    assert_receive {:keypad_input,
                    %{
                      participant_id: ^callee_id,
                      key: "2",
                      source: :media_stream,
                      event_id: "stream-initial:2"
                    }}
  end

  test "submits the same outbound-leg contract through a configured Twilio service", context do
    service = twilio_service(self(), answering_machine_detection: :detect)
    request = %{request() | service_id: "twilio-primary"}

    assert {:ok, leg} =
             LegSupervisor.start_outgoing(
               LegSupervisor,
               context.leg_id,
               request,
               service,
               context.media_admission
             )

    assert :ok = OutgoingLeg.await(leg, 1_000)
    assert_receive {:test_twilio_dial, dial}

    assert dial.leg_id == context.leg_id
    assert dial.from == "+15550001000"
    assert dial.to == "+15550001001"
    assert dial.answering_machine_detection == :detect

    assert dial.callback_url ==
             "https://voice.example.test/voice/api/telephony/twilio/outbound_ingress/events/#{context.leg_id}"

    assert {:ok, binding} = consume_media(context.media_admission, dial.media_url, service)
    assert binding.provider == :twilio
    assert binding.leg == leg
    assert binding.provider_call_control_id == "CA00000000000000000000000000000001"
    assert binding.provider_call_leg_id == "CA00000000000000000000000000000001"
    assert binding.provider_call_session_id == nil
  end

  test "a scoped outgoing owner remains discoverable by provider leg without client state",
       context do
    original = service(self(), [])

    reference = %{
      original.identity.service_reference
      | credential_owner: :platform,
        application_owner: :platform,
        credential_name: "telnyx"
    }

    service = %{original | identity: %{original.identity | service_reference: reference}}
    request = %{request() | service_reference: reference}

    assert {:ok, leg} =
             LegSupervisor.start_outgoing(
               LegSupervisor,
               context.leg_id,
               request,
               service,
               context.media_admission
             )

    assert :ok = OutgoingLeg.await(leg, 1_000)

    assert_receive {:test_telephony_dial, dial}
    assert dial.callback_url == "https://voice.example.test/voice/webhooks/platform/telnyx"

    body =
      JSON.encode!(%{
        data: %{
          payload: %{connection_id: "voice-application-1", call_leg_id: "outbound-call-leg"}
        }
      })

    assert {:ok, ^service, {:outgoing, ^leg}} =
             Vxpipe.Gateway.Telephony.WebhookService.scoped_telnyx_owner(:platform, body)
  end

  test "a service without a default number still dials the request from", context do
    service = service(self(), outbound_number: nil)

    assert {:ok, leg} =
             LegSupervisor.start_outgoing(
               LegSupervisor,
               context.leg_id,
               request(),
               service,
               context.media_admission
             )

    assert :ok = OutgoingLeg.await(leg, 1_000)
    assert_receive {:test_telephony_dial, %{from: "+15550001000", to: "+15550001001"}}
  end

  test "a request without a from is rejected before submitting a dial", context do
    service = service(self(), outbound_number: nil)

    assert {:ok, leg} =
             LegSupervisor.start_outgoing(
               LegSupervisor,
               context.leg_id,
               %{request() | from: nil},
               service,
               context.media_admission
             )

    assert {:error, :invalid_outbound_telephony_request} = OutgoingLeg.await(leg, 1_000)
    refute_receive {:test_telephony_dial, _request}
  end

  test "adopts a signed outgoing event after an unknown submission", context do
    service = service(self(), api_key: "unknown:#{:erlang.pid_to_list(self())}")
    request = request()

    assert {:ok, leg} =
             LegSupervisor.start_outgoing(
               LegSupervisor,
               context.leg_id,
               request,
               service,
               context.media_admission
             )

    assert {:ok, :unknown} = OutgoingLeg.await(leg, 1_000)
    assert_receive {:test_telephony_dial, dial}

    mismatched = %{outgoing_event(context.leg_id) | to: "+15550001002"}

    assert {:error, :telephony_leg_mismatch} =
             CallIngress.handle_event([], service, mismatched, {:outgoing, leg})

    event = outgoing_event(context.leg_id)
    assert :ok = CallIngress.handle_event([], service, event, {:outgoing, leg})

    assert {:ok, ^leg} =
             LegSupervisor.lookup(service.identity, "outbound-call-leg")

    assert {:ok, binding} = consume_media(context.media_admission, dial.media_url, service)
    assert binding.leg == leg
    assert binding.provider_call_control_id == event.provider_call_control_id
    assert binding.provider_call_leg_id == event.provider_call_leg_id
    assert binding.provider_call_session_id == event.provider_call_session_id
  end

  test "adopts an out-of-order Twilio answered callback after an unknown submission", context do
    service =
      twilio_service(self(),
        auth_token: "unknown:#{:erlang.pid_to_list(self())}"
      )

    request = %{request() | service_id: "twilio-primary"}

    assert {:ok, leg} =
             LegSupervisor.start_outgoing(
               LegSupervisor,
               context.leg_id,
               request,
               service,
               context.media_admission
             )

    assert {:ok, :unknown} = OutgoingLeg.await(leg, 1_000)
    assert_receive {:test_twilio_dial, dial}

    event = twilio_answered_event(context.leg_id)
    assert :ok = CallIngress.handle_event([], service, event, {:outgoing, leg})
    refute_receive {:test_twilio_dial, _duplicate}

    assert {:ok, ^leg} =
             LegSupervisor.lookup(service.identity, event.provider_call_leg_id)

    assert {:ok, binding} = consume_media(context.media_admission, dial.media_url, service)
    assert binding.leg == leg
    assert binding.provider_call_control_id == event.provider_call_control_id
    assert binding.provider_call_leg_id == event.provider_call_leg_id
    assert binding.provider_call_session_id == nil
  end

  test "the engine connector resolves the tenant service and starts one supervised leg",
       context do
    registry =
      Vxpipe.Gateway.TestTelephonyServiceRepository.registry(
        enabled: true,
        services: [service_options(self())]
      )

    connector = [
      leg_id: fn -> context.leg_id end,
      leg_supervisor: LegSupervisor,
      media_admission: context.media_admission,
      service_registry: registry
    ]

    assert {:ok,
            %OutgoingLegReference{
              leg: leg,
              leg_id: leg_id,
              supervisor: LegSupervisor
            }} = OutgoingLegConnector.connect(connector, request(), 1_000)

    assert is_pid(leg)
    assert leg_id == context.leg_id
    assert_receive {:test_telephony_dial, %{leg_id: ^leg_id}}
    refute_receive {:test_telephony_dial, _duplicate}
    assert {:ok, ^leg} = LegSupervisor.lookup_outgoing(leg_id)
  end

  test "configured machine detection ends the exact attempted leg once", context do
    service = service(self(), answering_machine_detection: :detect)
    leg = start_accepted_leg(context, service)
    monitor = Process.monitor(leg)

    assert :ok = OutgoingLeg.dispatch(leg, answering_machine_event(:machine), 1_000)

    assert_receive {:test_telephony_end_leg,
                    %EndLeg{
                      leg: %LegReference{
                        leg_id: leg_id,
                        provider_call_control_id: "outbound-call-control"
                      },
                      reason: :answering_machine
                    }}

    assert leg_id == context.leg_id
    assert :ok = OutgoingLeg.dispatch(leg, ended_event(:hangup), 1_000)
    assert_receive {:DOWN, ^monitor, :process, ^leg, :normal}
    refute_receive {:test_telephony_end_leg, _duplicate}
  end

  test "human and unknown detection keep waiting for explicit acceptance", context do
    service = service(self(), answering_machine_detection: :detect)
    leg = start_accepted_leg(context, service)

    assert :ok = OutgoingLeg.dispatch(leg, answering_machine_event(:human), 1_000)
    assert :ok = OutgoingLeg.dispatch(leg, answering_machine_event(:unknown), 1_000)
    refute_receive {:test_telephony_end_leg, _request}
    assert {:ok, ^leg} = LegSupervisor.lookup_outgoing(context.leg_id)
  end

  test "disabled detection and mismatched lifecycle evidence cannot end the leg", context do
    leg = start_accepted_leg(context, service(self(), []))

    assert :ok = OutgoingLeg.dispatch(leg, answering_machine_event(:machine), 1_000)

    mismatched = %{
      ended_event(:failed)
      | provider_call_control_id: "another-call-control"
    }

    assert {:error, :telephony_leg_mismatch} = OutgoingLeg.dispatch(leg, mismatched, 1_000)
    refute_receive {:test_telephony_end_leg, _request}
    assert {:ok, ^leg} = LegSupervisor.lookup_outgoing(context.leg_id)
  end

  test "a carrier-ended event retires locally without a redundant hangup", context do
    leg = start_accepted_leg(context, service(self(), []))
    monitor = Process.monitor(leg)

    assert :ok = OutgoingLeg.dispatch(leg, ended_event(:busy), 1_000)

    assert_receive {:DOWN, ^monitor, :process, ^leg, :normal}
    refute_receive {:test_telephony_end_leg, _request}
  end

  test "reports one carrier leg and its provider-timed connection duration", context do
    service = service(self(), [])
    started_at = ~U[2026-09-12 04:00:00.000Z]

    assert {:ok, leg} =
             LegSupervisor.start_outgoing(
               LegSupervisor,
               context.leg_id,
               request(),
               service,
               context.media_admission,
               usage_reporter: {Vxpipe.Gateway.TestUsageReporter, self()},
               usage_clock: fn -> started_at end
             )

    assert :ok = OutgoingLeg.await(leg, 1_000)
    assert_receive {:test_usage_observations, [started]}
    assert_receive {:test_telephony_dial, _dial}
    assert_receive {:test_usage_observations, [identified]}

    assert started.measurement.component == "carrier_legs"
    assert started.measurement.quantity == 1
    assert started.attribution.leg_id == context.leg_id
    assert started.provider.operation_id == nil

    assert identified.provider.name == "telnyx"
    assert identified.provider.integration_id == "telnyx-primary"
    assert identified.provider.operation_id == "outbound-call-leg"
    assert identified.provider.session_id == "outbound-call-session"

    answered =
      lifecycle_event(:answered,
        provider_event_id: "event-answered-usage",
        occurred_at: ~U[2026-09-12 04:00:03.250Z]
      )

    assert :ok = OutgoingLeg.dispatch(leg, answered, 1_000)
    assert_receive {:test_usage_observations, [connected]}
    assert connected.measurement == nil
    assert connected.delivery_id == "event-answered-usage"

    assert :ok = OutgoingLeg.dispatch(leg, answered, 1_000)
    refute_receive {:test_usage_observations, _duplicate_connected}

    mismatched = %{
      ended_event(:hangup)
      | provider_event_id: "event-ended-mismatched-usage",
        provider_call_control_id: "another-call-control",
        occurred_at: ~U[2026-09-12 04:01:00.000Z]
    }

    assert {:error, :telephony_leg_mismatch} = OutgoingLeg.dispatch(leg, mismatched, 1_000)
    refute_receive {:test_usage_observations, _mismatched_usage}

    monitor = Process.monitor(leg)

    ended =
      lifecycle_event(:ended,
        provider_event_id: "event-ended-usage",
        occurred_at: ~U[2026-09-12 04:01:08.750Z],
        end_reason: :hangup
      )

    assert :ok = OutgoingLeg.dispatch(leg, ended, 1_000)
    assert_receive {:test_usage_observations, [duration]}
    assert duration.outcome == :succeeded
    assert duration.measurement.component == "connection_duration"
    assert duration.measurement.quantity == 65_500
    assert duration.measurement.provenance == :provider_reported
    assert duration.provider.operation_id == "outbound-call-leg"
    assert duration.delivery_id == "event-ended-usage"
    assert_receive {:DOWN, ^monitor, :process, ^leg, :normal}
  end

  for failure <- [:media_unavailable, :expired_deadline] do
    test "retains one validated attempt when preparation fails with #{failure}", context do
      runtime = [usage_reporter: {Vxpipe.Gateway.TestUsageReporter, self()}]

      runtime =
        if unquote(failure) == :expired_deadline,
          do: Keyword.merge(runtime, deadline_ms: 10, monotonic_clock: fn -> 10 end),
          else: runtime

      assert {:ok, leg} =
               LegSupervisor.start_outgoing(
                 LegSupervisor,
                 context.leg_id,
                 request(),
                 service(self(), []),
                 :unavailable_outgoing_test_media_admission,
                 runtime
               )

      expected =
        if unquote(failure) == :expired_deadline,
          do: :outbound_connection_unavailable,
          else: :media_admission_unavailable

      assert {:error, ^expected} = OutgoingLeg.await(leg, 1_000)
      assert :ok = OutgoingLeg.disconnect(leg, 1_000)
      OutgoingLeg.abandon(leg)
      assert {:error, ^expected} = OutgoingLeg.await(leg, 1_000)
      assert_receive {:test_usage_observations, [started]}
      assert_receive {:test_usage_observations, [failed]}
      assert started.measurement.component == "carrier_legs"
      assert failed.attempt_id == started.attempt_id
      assert failed.outcome == :failed
      assert failed.measurement == nil
      assert failed.provider.operation_id == nil
      refute_received {:test_usage_observations, _}
      refute_received {:test_telephony_dial, _}
    end
  end

  for invalid <- [:request, :service] do
    test "invalid #{invalid} is rejected before usage or media access", context do
      request =
        if unquote(invalid) == :request, do: %{request() | from: "invalid"}, else: request()

      service = service(self(), [])

      service =
        if unquote(invalid) == :service,
          do: %{service | identity: %{service.identity | provider: :other}},
          else: service

      assert {:ok, leg} =
               LegSupervisor.start_outgoing(
                 LegSupervisor,
                 context.leg_id,
                 request,
                 service,
                 :unavailable_outgoing_test_media_admission,
                 usage_reporter: {Vxpipe.Gateway.TestUsageReporter, self()}
               )

      assert {:error, :invalid_outbound_telephony_request} = OutgoingLeg.await(leg, 1_000)
      refute_received {:test_usage_observations, _}
      refute_received {:test_telephony_dial, _}
    end
  end

  test "retains a rejected carrier dial without inventing duration or provider identity",
       context do
    service = service(self(), api_key: "reject:#{:erlang.pid_to_list(self())}")

    assert {:ok, leg} =
             LegSupervisor.start_outgoing(
               LegSupervisor,
               context.leg_id,
               request(),
               service,
               context.media_admission,
               usage_reporter: {Vxpipe.Gateway.TestUsageReporter, self()}
             )

    assert {:error, :command_rejected} = OutgoingLeg.await(leg, 1_000)
    assert_receive {:test_usage_observations, [started]}
    assert_receive {:test_telephony_dial, _dial}
    assert_receive {:test_usage_observations, [failed]}

    assert started.measurement.component == "carrier_legs"
    assert failed.outcome == :failed
    assert failed.measurement == nil
    assert failed.provider.operation_id == nil
    assert failed.provider.session_id == nil
  end

  test "connector cleanup ends a known exact carrier leg before retiring it", context do
    availability = :atomics.new(1, [])
    :atomics.put(availability, 1, 1)

    registry =
      Vxpipe.Gateway.TestTelephonyServiceRepository.registry(
        enabled: true,
        services: [service_options(self())],
        service_availability: fn -> :atomics.get(availability, 1) == 1 end
      )

    connector = [
      leg_id: fn -> context.leg_id end,
      leg_supervisor: LegSupervisor,
      media_admission: context.media_admission,
      service_registry: registry
    ]

    assert {:ok, %OutgoingLegReference{leg: leg} = reference} =
             OutgoingLegConnector.connect(connector, request(), 1_000)

    assert_receive {:test_telephony_dial, _dial}
    monitor = Process.monitor(leg)
    :atomics.put(availability, 1, 0)

    assert :ok = OutgoingLegConnector.disconnect(connector, reference)

    assert_receive {:test_telephony_end_leg,
                    %EndLeg{
                      leg: %LegReference{
                        leg_id: leg_id,
                        provider_call_control_id: "outbound-call-control"
                      },
                      reason: :transfer_cancelled
                    }}

    assert leg_id == context.leg_id
    assert :ok = OutgoingLeg.dispatch(leg, ended_event(:hangup), 1_000)
    assert_receive {:DOWN, ^monitor, :process, ^leg, :normal}
    refute_receive {:test_telephony_end_leg, _duplicate}
  end

  test "failed fresh credentials create no leg, media reservation or dial", context do
    repository = Vxpipe.Gateway.TestTelephonyServiceRepository
    snapshot = repository.snapshot(service_options(self()))

    revoked = %{
      snapshot
      | credential: %{
          snapshot.credential
          | credential: %{snapshot.credential.credential | status: :revoked}
        }
    }

    media_before = :sys.get_state(context.media_admission)

    for result <- [
          {:error, :service_not_found},
          {:error, :repository_unavailable},
          {:ok, revoked}
        ] do
      registry =
        ServiceRegistry.init!(
          enabled: true,
          public_base_url: "https://voice.example.test/voice",
          telephony_service_repository: {repository, fn :resolve, _arguments -> result end}
        )

      connector = [
        service_registry: registry,
        media_admission: context.media_admission,
        leg_id: fn ->
          send(self(), :unexpected_leg_allocation)
          context.leg_id
        end
      ]

      assert {:error, :outbound_connection_unavailable} =
               OutgoingLegConnector.connect(connector, request(), 1_000)

      assert {:error, :leg_not_found} = LegSupervisor.lookup_outgoing(context.leg_id)
      assert :sys.get_state(context.media_admission) == media_before
      refute_receive :unexpected_leg_allocation
      refute_receive {:test_telephony_dial, _request}
    end
  end

  test "a verified retired owner cannot deliver to a replacement leg", context do
    service = service(self(), [])
    leg = start_accepted_leg(context, service)

    body =
      JSON.encode!(%{
        "data" => %{
          "payload" => %{
            "connection_id" => service.identity.provider_connection_id,
            "call_leg_id" => "outbound-call-leg",
            "client_state" => Vxpipe.Providers.Telnyx.ClientState.encode(context.leg_id)
          }
        }
      })

    assert {:ok, ^service, {:outgoing, ^leg} = owner} =
             Vxpipe.Gateway.Telephony.WebhookService.scoped_telnyx_owner(
               service.identity.service_reference.credential_owner,
               body
             )

    monitor = Process.monitor(leg)
    :ok = LegSupervisor.stop_outgoing(context.leg_id)
    assert_receive {:DOWN, ^monitor, :process, ^leg, :shutdown}

    replacement = start_accepted_leg(context, service)

    assert {:error, :telephony_leg_mismatch} =
             CallIngress.handle_event([], service, ended_event(:hangup), owner)

    assert {:ok, ^replacement} = LegSupervisor.lookup_outgoing(context.leg_id)
    assert :ok = OutgoingLeg.await(replacement, 1_000)
    refute_receive {:test_telephony_end_leg, _request}
  end

  test "credential lookup cannot start a dial after the connector deadline", context do
    repository = Vxpipe.Gateway.TestTelephonyServiceRepository
    snapshot = repository.snapshot(service_options(self()))
    clock = :atomics.new(1, [])

    registry =
      ServiceRegistry.init!(
        enabled: true,
        public_base_url: "https://voice.example.test/voice",
        adapters: %{telnyx: Vxpipe.Gateway.TestTelephonyAdapter},
        telephony_service_repository:
          {repository,
           fn :resolve, _arguments ->
             :atomics.put(clock, 1, 100)
             {:ok, snapshot}
           end}
      )

    connector = [
      leg_id: fn -> context.leg_id end,
      leg_supervisor: LegSupervisor,
      media_admission: context.media_admission,
      service_registry: registry,
      monotonic_clock: fn -> :atomics.get(clock, 1) end
    ]

    assert {:error, :outbound_connection_unavailable} =
             OutgoingLegConnector.connect(connector, request(), 50)

    :atomics.put(clock, 1, 0)
    entry = %{request() | entry_attempt: make_ref()}
    assert {:error, :not_submitted} = OutgoingLegConnector.connect(connector, entry, 50)

    assert {:error, :leg_not_found} = LegSupervisor.lookup_outgoing(context.leg_id)
    refute_receive {:test_telephony_dial, _request}
  end

  defp managed_room(availability \\ :available) do
    {:ok, command} =
      Vxpipe.CallEngine.Command.CreateRoom.new(
        tenant_id: request().tenant_id,
        actor_id: "managed-test",
        deadline: DateTime.add(DateTime.utc_now(), 60, :second)
      )

    {:ok, room} = Vxpipe.CallEngine.create_room(command)
    request = %{request() | room_id: room.room_id, incarnation_id: room.incarnation_id}
    scope = %{tenant_key: request.tenant_id, call_id: request.call_id, room_id: request.room_id}
    binding = Map.put(scope, :incarnation_id, room.incarnation_id)

    tracker =
      if availability == :missing do
        nil
      else
        {:ok, tracker} = Vxpipe.Gateway.CallCleanupSupervisor.start_new(binding)
        if availability == :sealed, do: Vxpipe.Gateway.CallCleanup.seal(tracker)
        tracker
      end

    on_exit(fn ->
      Vxpipe.CallEngine.end_call(request.tenant_id, request.room_id, request.incarnation_id)

      case Vxpipe.Gateway.CallCleanupSupervisor.lookup(binding) do
        {:ok, tracker} ->
          DynamicSupervisor.terminate_child(Vxpipe.Gateway.CallCleanupSupervisor, tracker)

        _ ->
          :ok
      end
    end)

    %{request: request, binding: binding, scope: scope, tracker: tracker}
  end

  defp managed_options(managed, result \\ &{:ok, &1}) do
    [
      cleanup_scope: managed.scope,
      cleanup_options: [
        retry_ms: 1,
        calls_options: [
          usage_repository: {Vxpipe.Gateway.TestFinalUsageRepository, {self(), result}}
        ]
      ]
    ]
  end

  defp start_managed_leg(c, managed, service) do
    LegSupervisor.start_outgoing(
      LegSupervisor,
      c.leg_id,
      managed.request,
      service,
      c.media_admission,
      managed_options(managed)
    )
  end

  defp stop_managed_room(managed),
    do:
      Vxpipe.CallEngine.end_call(
        managed.request.tenant_id,
        managed.request.room_id,
        managed.request.incarnation_id
      )

  defp await_cleanup_complete(tracker) do
    case Vxpipe.Gateway.CallCleanup.observe(tracker) do
      {:ok, %{status: :complete}} -> :ok
      {:ok, _} -> assert_receive {:call_cleanup_changed, ^tracker, %{status: :complete}}, 1_000
    end
  end

  defp start_probe_command(:dial, service, leg_id) do
    DialSupervisor.submit(self(), service, %Dial{
      leg_id: leg_id,
      from: "+15550001000",
      to: "+15550001001",
      callback_url: "https://example.test/callback",
      media_url: "wss://example.test/media",
      answering_machine_detection: :disabled
    })
  end

  defp start_probe_command(:end, service, leg_id),
    do: DialSupervisor.end_leg(self(), service, leg_id, "outbound-call-control", :call_cancelled)

  defp request do
    %OutboundLegRequest{
      tenant_id: "tenantkey1234567",
      actor_id: "actor-outbound",
      call_id: "call-outbound",
      room_id: "room-outbound",
      incarnation_id: "rinc-outbound",
      participant_id: "participant-support",
      service_id: "telnyx-primary",
      service_reference:
        Vxpipe.Gateway.TestTelephonyServiceRepository.reference(service_options(self())),
      from: "+15550001000",
      to: "+15550001001"
    }
  end

  defp service(observer, overrides) do
    assert {:ok, service} =
             ConfiguredService.new(service_options(observer, overrides))

    %{
      service
      | identity: %{
          service.identity
          | service_reference:
              Vxpipe.Gateway.TestTelephonyServiceRepository.reference(
                service_options(observer, overrides)
              )
        }
    }
  end

  defp service_options(observer, overrides \\ []) do
    Keyword.merge(
      [
        id: "telnyx-primary",
        ingress_key: "outbound_ingress",
        scope: {:tenant, "tenantkey1234567"},
        provider: :telnyx,
        provider_connection_id: "voice-application-1",
        public_key: Base.encode64(:binary.copy(<<1>>, 32)),
        api_key: "observer:#{:erlang.pid_to_list(observer)}",
        outbound_number: "+15550001000",
        public_base_url: "https://voice.example.test/voice",
        adapter: Vxpipe.Gateway.TestTelephonyAdapter
      ],
      overrides
    )
  end

  defp twilio_service(observer, overrides) do
    options =
      Keyword.merge(
        [
          id: "twilio-primary",
          ingress_key: "outbound_ingress",
          scope: {:tenant, "tenantkey1234567"},
          provider: :twilio,
          account_sid: "AC00000000000000000000000000000000",
          auth_token: "observer:#{:erlang.pid_to_list(observer)}",
          outbound_number: "+15550001000",
          public_base_url: "https://voice.example.test/voice",
          adapter: Vxpipe.Gateway.TestTwilioTelephonyAdapter
        ],
        overrides
      )

    assert {:ok, service} = ConfiguredService.new(options)

    %{
      service
      | identity: %{
          service.identity
          | service_reference: Vxpipe.Gateway.TestTelephonyServiceRepository.reference(options)
        }
    }
  end

  defp start_accepted_leg(context, service) do
    assert {:ok, leg} =
             LegSupervisor.start_outgoing(
               LegSupervisor,
               context.leg_id,
               request(),
               service,
               context.media_admission
             )

    assert :ok = OutgoingLeg.await(leg, 1_000)
    assert_receive {:test_telephony_dial, %{leg_id: leg_id}}
    assert leg_id == context.leg_id
    leg
  end

  defp answering_machine_event(result) do
    lifecycle_event(:answering_machine,
      answering_machine: result,
      provider_event_id: "event-amd-#{result}"
    )
  end

  defp ended_event(reason) do
    lifecycle_event(:ended, end_reason: reason, provider_event_id: "event-ended-#{reason}")
  end

  defp lifecycle_event(kind, overrides) do
    struct!(
      Event,
      Keyword.merge(
        [
          kind: kind,
          provider: :telnyx,
          provider_event_id: "event-lifecycle",
          provider_connection_id: "voice-application-1",
          provider_call_control_id: "outbound-call-control",
          provider_call_leg_id: "outbound-call-leg",
          provider_call_session_id: "outbound-call-session",
          occurred_at: ~U[2026-09-11 14:30:00Z],
          occurred_at_provenance: :provider_reported
        ],
        overrides
      )
    )
  end

  defp outgoing_event(leg_id) do
    %Event{
      kind: :outgoing,
      provider: :telnyx,
      provider_event_id: "event-outgoing",
      provider_connection_id: "voice-application-1",
      provider_call_control_id: "outbound-call-control",
      provider_call_leg_id: "outbound-call-leg",
      provider_call_session_id: "outbound-call-session",
      leg_id: leg_id,
      occurred_at: ~U[2026-09-11 13:45:00Z],
      occurred_at_provenance: :provider_reported,
      from: "+15550001000",
      to: "+15550001001"
    }
  end

  defp twilio_answered_event(leg_id) do
    %Event{
      kind: :answered,
      provider: :twilio,
      provider_event_id: "CA00000000000000000000000000000002:status:2",
      provider_connection_id: "AC00000000000000000000000000000000",
      provider_call_control_id: "CA00000000000000000000000000000002",
      provider_call_leg_id: "CA00000000000000000000000000000002",
      provider_call_session_id: nil,
      leg_id: leg_id,
      occurred_at: ~U[2026-09-11 13:46:00Z],
      occurred_at_provenance: :locally_measured,
      sequence_number: 2,
      from: "+15550001000",
      to: "+15550001001"
    }
  end

  defp consume_media(media_admission, media_url, service) do
    %URI{path: path} = URI.parse(media_url)
    [token | _rest] = path |> String.split("/", trim: true) |> Enum.reverse()

    if service.identity.provider == :twilio,
      do: MediaAdmission.consume(media_admission, "outbound_ingress", token, service),
      else: MediaAdmission.consume(media_admission, "outbound_ingress", token)
  end

  defp direct_event(event),
    do: %{
      event
      | connection_type: "memory",
        remote_attempt_id: "outbound-attempt",
        provider_call_control_id: nil,
        provider_call_leg_id: nil,
        provider_call_session_id: nil
    }
end
