defmodule Vxpipe.CallEngine.Tool.InvocationRegistryTest do
  use ExUnit.Case, async: false

  @admission_event [:vxpipe, :call_engine, :background_tool, :admission]
  @handoff_event [:vxpipe, :call_engine, :background_tool, :handoff]
  @stop_event [:vxpipe, :call_engine, :background_tool, :stop]

  alias Vxpipe.CallEngine.ResolvedCallPlan.ToolBinding
  alias Vxpipe.CallEngine.TestSubmittedHostTool

  alias Vxpipe.CallEngine.Tool.{
    CompletionLease,
    Context,
    InvocationBinding,
    InvocationRegistry,
    InvocationStatus,
    InvocationSupervisor
  }

  setup do
    Application.put_env(:vxpipe_call_engine, :submitted_host_tool_observer, self())

    on_exit(fn ->
      Application.delete_env(:vxpipe_call_engine, :submitted_host_tool_observer)
    end)
  end

  @doc false
  def handle_telemetry(event, measurements, metadata, test) do
    send(test, {:invocation_telemetry, event, measurements, metadata})
  end

  for action <- [:rearm, :detach, :interrupt, :answer] do
    @tag held_action: action
    test "a held completion is claimed once unless retired by #{action}", %{held_action: action} do
      {registry, _} = start_registry(maximum_invocations: 1)
      ctx = context()

      update = fn op ->
        InvocationRegistry.update_source(
          registry,
          ctx.source_participant_id,
          ctx.connection_id,
          op
        )
      end

      hold = fn ->
        InvocationRegistry.hold_source(
          registry,
          ctx.source_participant_id,
          ctx.connection_id,
          "checking?",
          1
        )
      end

      assert {:accepted, :blocking} =
               InvocationRegistry.submit(
                 registry,
                 host_binding(:blocking),
                 %{"value" => "wait"},
                 ctx,
                 "held"
               )

      assert_receive {:submitted_host_tool_started, worker, "wait"}
      assert :ok = update.(:interrupt)
      assert :ok = hold.()

      if action == :rearm do
        assert :ok = update.(:interrupt)
        assert :ok = hold.()
      end

      send(worker, :release_submitted_host_tool)
      assert_receive {:vxpipe_tool_completion_available, ^registry, "held"}
      assert {:ok, lease} = InvocationRegistry.lease_next(registry, "consumer")
      if action == :rearm, do: assert(lease.source_retired?)
      if action in [:detach, :interrupt], do: assert(:ok == update.(action))

      if action == :answer,
        do: assert({:ok, "checking?", 1} == InvocationRegistry.take_hold(registry, lease))

      assert {:error, :retired} = InvocationRegistry.take_hold(registry, lease)
    end
  end

  test "retains one idempotent invocation through leased completion and explicit consumption" do
    {registry, _supervisor} = start_registry(maximum_invocations: 1)
    assert {:ok, readiness, :ready} = InvocationRegistry.readiness(registry)
    context = context()
    blocking = host_binding(:blocking)

    assert {:accepted, :blocking} =
             InvocationRegistry.submit(
               registry,
               blocking,
               %{"value" => "first"},
               context,
               "invocation-one"
             )

    assert_receive {:submitted_host_tool_started, execution, "first"}
    assert {:ok, ^readiness, :ready} = InvocationRegistry.readiness(registry)

    assert {:ok,
            [
              %InvocationStatus{
                invocation_id: "invocation-one",
                tool_name: "submitted_host_tool",
                conversation_mode: :blocking,
                source_turn_id: "turn-demo",
                status: :running
              }
            ]} = InvocationRegistry.snapshot(registry)

    assert {:accepted, :blocking} =
             InvocationRegistry.submit(
               registry,
               blocking,
               %{"value" => "first"},
               context,
               "invocation-one"
             )

    refute_receive {:submitted_host_tool_started, _duplicate, "first"}

    assert {:error, :rejected} =
             InvocationRegistry.submit(
               registry,
               blocking,
               %{"value" => "changed"},
               context,
               "invocation-one"
             )

    assert {:error, :saturated} =
             InvocationRegistry.submit(
               registry,
               blocking,
               %{"value" => "second"},
               context,
               "invocation-two"
             )

    send(execution, :release_submitted_host_tool)
    assert_receive {:vxpipe_tool_completion_available, ^registry, "invocation-one"}

    assert {:ok, [%InvocationStatus{invocation_id: "invocation-one", status: :terminal_queued}]} =
             InvocationRegistry.snapshot(registry)

    assert {:error, :saturated} =
             InvocationRegistry.submit(
               registry,
               blocking,
               %{"value" => "second"},
               context,
               "invocation-two"
             )

    assert {:ok,
            %CompletionLease{
              invocation_id: "invocation-one",
              consumer_id: "continuation-one",
              completion: completion,
              lease_id: first_lease_id
            }} = InvocationRegistry.lease_next(registry, "continuation-one")

    assert completion.outcome == {:ok, %{"value" => "first"}}
    refute inspect(:sys.get_state(registry)) =~ "first"
    refute inspect(completion) =~ "first"

    assert {:ok,
            [%InvocationStatus{invocation_id: "invocation-one", status: :completion_admitted}]} =
             InvocationRegistry.snapshot(registry)

    assert :ok =
             InvocationRegistry.release_completion(
               registry,
               "invocation-one",
               first_lease_id
             )

    assert_receive {:vxpipe_tool_completion_available, ^registry, "invocation-one"}

    assert {:ok, %CompletionLease{lease_id: second_lease_id}} =
             InvocationRegistry.lease_next(registry, "continuation-two")

    refute second_lease_id == first_lease_id

    assert :ok =
             InvocationRegistry.acknowledge_completion(
               registry,
               "invocation-one",
               second_lease_id
             )

    assert {:ok, []} = InvocationRegistry.snapshot(registry)
    assert {:ok, ^readiness, :ready} = InvocationRegistry.readiness(registry)

    assert {:error, :rejected} =
             InvocationRegistry.submit(
               registry,
               blocking,
               %{"value" => "first"},
               context,
               "invocation-one"
             )

    non_blocking = host_binding(:non_blocking)

    assert {:accepted, :non_blocking} =
             InvocationRegistry.submit(
               registry,
               non_blocking,
               %{"value" => "second"},
               context,
               "invocation-two"
             )

    assert_receive {:submitted_host_tool_started, second_execution, "second"}
    send(second_execution, :release_submitted_host_tool)
  end

  test "exposes only the canonical running execution for scoped platform control" do
    {registry, _supervisor} = start_registry(maximum_invocations: 1, invocation_timeout_ms: 2_000)
    binding = host_binding(:non_blocking)
    arguments = %{"value" => "private-control-arguments"}
    submitted_context = context()
    before_submit = System.monotonic_time(:millisecond)

    assert {:accepted, :non_blocking} =
             InvocationRegistry.submit(
               registry,
               binding,
               arguments,
               submitted_context,
               "control-call"
             )

    after_submit = System.monotonic_time(:millisecond)
    assert_receive {:submitted_host_tool_started, task, "private-control-arguments"}
    assert {:ok, execution} = InvocationRegistry.running_execution(registry, "control-call")
    assert execution.invocation_id == "control-call"
    assert execution.binding == binding
    assert execution.arguments == arguments
    assert execution.context == %{submitted_context | tool_call_id: "control-call"}
    assert execution.completion_target == self()
    assert is_pid(execution.worker)
    assert execution.worker != task
    assert execution.deadline_ms >= before_submit + 2_000
    assert execution.deadline_ms <= after_submit + 2_000

    assert {:accepted, :non_blocking} =
             InvocationRegistry.submit(
               registry,
               binding,
               arguments,
               submitted_context,
               "control-call"
             )

    assert {:ok, ^execution} = InvocationRegistry.running_execution(registry, "control-call")
    assert {:error, :unavailable} = InvocationRegistry.running_execution(registry, "other-call")
    refute inspect(:sys.get_state(registry)) =~ "private-control-arguments"
    send(task, :release_submitted_host_tool)
    assert_receive {:vxpipe_tool_completion_available, ^registry, "control-call"}
    assert {:error, :unavailable} = InvocationRegistry.running_execution(registry, "control-call")
    assert {:ok, lease} = InvocationRegistry.lease_next(registry, "control-consumer")
    assert {:error, :unavailable} = InvocationRegistry.running_execution(registry, "control-call")

    assert :ok =
             InvocationRegistry.acknowledge_completion(registry, "control-call", lease.lease_id)

    assert {:error, :unavailable} = InvocationRegistry.running_execution(registry, "control-call")
  end

  test "a running worker cannot authorize control beyond its invocation deadline" do
    {registry, _supervisor} = start_registry(maximum_invocations: 1, invocation_timeout_ms: 500)

    assert {:accepted, :non_blocking} =
             InvocationRegistry.submit(
               registry,
               host_binding(:non_blocking),
               %{"value" => "deadline"},
               context(),
               "deadline-control"
             )

    assert_receive {:submitted_host_tool_started, _task, "deadline"}
    assert {:ok, execution} = InvocationRegistry.running_execution(registry, "deadline-control")
    :ok = :sys.suspend(execution.worker)

    on_exit(fn ->
      try do
        :sys.resume(execution.worker)
      catch
        :exit, _reason -> :ok
      end
    end)

    remaining = max(0, execution.deadline_ms - System.monotonic_time(:millisecond))
    Process.send_after(self(), :control_deadline_reached, remaining + 10)
    assert_receive :control_deadline_reached, 1_000

    assert {:error, :unavailable} =
             InvocationRegistry.running_execution(registry, "deadline-control")

    :ok = :sys.resume(execution.worker)
    assert_receive {:vxpipe_tool_completion_available, ^registry, "deadline-control"}
  end

  test "running execution lookup rejects unavailable registries and malformed identifiers" do
    {registry, _supervisor} = start_registry(maximum_invocations: 1)
    assert {:error, :unavailable} = InvocationRegistry.running_execution(registry, nil)
    assert {:error, :unavailable} = InvocationRegistry.running_execution(registry, "")

    assert {:error, :unavailable} =
             InvocationRegistry.running_execution(registry, String.duplicate("x", 257))

    assert {:error, :unavailable} =
             InvocationRegistry.running_execution(:missing_idle_registry, "call")
  end

  test "does not start work after bounded submission reports unavailable" do
    {registry, _supervisor} = start_registry(maximum_invocations: 1)
    :ok = :sys.suspend(registry)

    on_exit(fn ->
      try do
        :sys.resume(registry)
      catch
        :exit, _reason -> :ok
      end
    end)

    submission =
      Task.async(fn ->
        InvocationRegistry.submit(
          registry,
          host_binding(:blocking),
          %{"value" => "must-not-start"},
          context(),
          "expired-submission"
        )
      end)

    assert {:error, :unavailable} = Task.await(submission, 3_000)

    :ok = :sys.resume(registry)
    assert {:ok, []} = InvocationRegistry.snapshot(registry)
    refute_receive {:submitted_host_tool_started, _execution, "must-not-start"}
  end

  test "emits bounded telemetry as submitted work is admitted, settled, and consumed" do
    attach_telemetry()
    {registry, _supervisor} = start_registry(maximum_invocations: 1)

    assert {:accepted, :non_blocking} =
             InvocationRegistry.submit(
               registry,
               host_binding(:non_blocking),
               %{"value" => "telemetry-private-value"},
               context(),
               "telemetry-private-invocation"
             )

    assert_receive {:invocation_telemetry, @admission_event, %{count: 1, reserved: 1, limit: 1},
                    %{outcome: :accepted}}

    assert_receive {:submitted_host_tool_started, execution, "telemetry-private-value"}
    send(execution, :release_submitted_host_tool)

    assert_receive {:invocation_telemetry, @stop_event, %{count: 1, duration: duration},
                    %{outcome: :ok}}

    assert is_integer(duration) and duration >= 0

    assert_receive {:invocation_telemetry, @handoff_event, %{count: 1, depth: 1, limit: 1},
                    %{outcome: :queued}}

    assert {:ok, %CompletionLease{lease_id: lease_id}} =
             InvocationRegistry.lease_next(registry, "telemetry-consumer")

    assert :ok =
             InvocationRegistry.acknowledge_completion(
               registry,
               "telemetry-private-invocation",
               lease_id
             )

    assert_receive {:invocation_telemetry, @handoff_event, %{count: 1, depth: 0, limit: 1},
                    %{outcome: :consumed}}
  end

  test "preparation cannot start work after submit and reconciliation expire" do
    {registry, supervisor} = start_registry(maximum_invocations: 1)
    tasks = start_supervised!({Task.Supervisor, name: __MODULE__.AdmissionTasks})
    :erlang.trace(registry, true, [:send])
    :ok = :sys.suspend(supervisor)

    try do
      submission =
        Task.Supervisor.async_nolink(tasks, fn ->
          InvocationRegistry.submit(
            registry,
            host_binding(:blocking),
            %{"value" => "expired-preparation"},
            context(),
            "expired-preparation"
          )
        end)

      assert_receive {:trace, ^registry, :send, {:"$gen_call", _, {:start_child, _}},
                      ^supervisor},
                     1_000

      assert {:error, :unavailable} = Task.await(submission, 3_000)
    after
      :sys.resume(supervisor)
      :erlang.trace(registry, false, [:send])
    end

    assert {:ok, []} = InvocationRegistry.snapshot(registry)
    assert DynamicSupervisor.which_children(supervisor) == []
    refute_receive {:submitted_host_tool_started, _, "expired-preparation"}
  end

  test "publishes one private usage boundary for an accepted invocation and its outcome" do
    {registry, _supervisor} =
      start_registry(
        maximum_invocations: 1,
        lifecycle_target: self(),
        usage: [call_id: "call-demo", activation_id: "activation-demo"]
      )

    binding = host_binding(:blocking)
    invocation_context = context()

    assert {:accepted, :blocking} =
             InvocationRegistry.submit(
               registry,
               binding,
               %{"value" => "private-value"},
               invocation_context,
               "usage-invocation"
             )

    assert_receive {:vxpipe_usage_observations, capability, [started]}
    assert capability == self()
    assert started.call_id == "call-demo"
    assert started.attribution.activation_id == "activation-demo"
    assert started.attribution.tool_call_id == "usage-invocation"
    assert started.outcome == :in_progress
    assert started.measurement.quantity == 1

    assert {:accepted, :blocking} =
             InvocationRegistry.submit(
               registry,
               binding,
               %{"value" => "private-value"},
               invocation_context,
               "usage-invocation"
             )

    refute_receive {:vxpipe_usage_observations, ^capability, [%{outcome: :in_progress}]}

    assert_receive {:submitted_host_tool_started, execution, "private-value"}
    send(execution, :release_submitted_host_tool)

    assert_receive {:vxpipe_usage_observations, ^capability, [completed]}
    assert completed.attempt_id == started.attempt_id
    assert completed.outcome == :succeeded
    assert completed.measurement == nil
    refute inspect(completed) =~ "private-value"
  end

  test "retains an unknown usage outcome when an accepted invocation times out" do
    {registry, _supervisor} =
      start_registry(
        maximum_invocations: 1,
        invocation_timeout_ms: 25,
        lifecycle_target: self(),
        usage: [call_id: "call-timeout", activation_id: "activation-timeout"]
      )

    assert {:accepted, :blocking} =
             InvocationRegistry.submit(
               registry,
               host_binding(:blocking),
               %{"value" => "private-timeout"},
               context(),
               "usage-timeout"
             )

    assert_receive {:vxpipe_usage_observations, capability, [started]}
    assert_receive {:submitted_host_tool_started, _execution, "private-timeout"}
    assert_receive {:vxpipe_usage_observations, ^capability, [terminal]}, 1_000
    assert terminal.attempt_id == started.attempt_id
    assert terminal.outcome == :unknown
    assert terminal.measurement == nil
  end

  defp start_registry(options) do
    activation_id = "act-registry-#{System.unique_integer([:positive])}"
    maximum_invocations = Keyword.fetch!(options, :maximum_invocations)

    supervisor =
      start_supervised!(
        {InvocationSupervisor,
         activation_id: activation_id, maximum_children: maximum_invocations}
      )

    registry_options = [
      activation_id: activation_id,
      participant_id: "agent-test",
      invocation_supervisor: supervisor,
      completion_target: self(),
      maximum_invocations: maximum_invocations,
      maximum_consumed_invocations: 4,
      invocation_timeout_ms: Keyword.get(options, :invocation_timeout_ms, 1_000),
      maximum_result_bytes: 4_096
    ]

    registry_options =
      registry_options
      |> put_optional(:lifecycle_target, Keyword.get(options, :lifecycle_target))
      |> put_optional(:usage, Keyword.get(options, :usage))

    registry = start_supervised!({InvocationRegistry, registry_options})

    {registry, supervisor}
  end

  defp put_optional(options, _key, nil), do: options
  defp put_optional(options, key, value), do: Keyword.put(options, key, value)

  defp host_binding(conversation_mode) do
    resolved = %ToolBinding{
      name: "submitted_host_tool",
      type: :host,
      conversation_mode: conversation_mode,
      action: TestSubmittedHostTool,
      remote: nil
    }

    assert {:ok, binding} = InvocationBinding.from_resolved(resolved)
    binding
  end

  defp context do
    %Context{
      tenant_id: "tenant-demo",
      room_id: "room-demo",
      incarnation_id: "incarnation-demo",
      agent_participant_id: "participant-agent",
      source_participant_id: "participant-caller",
      connection_id: "connection-caller",
      command_id: "command-demo",
      correlation_id: "turn-demo",
      agent_request_id: "request-demo",
      tool_call_id: nil
    }
  end

  defp attach_telemetry do
    handler_id = {__MODULE__, self(), make_ref()}

    :ok =
      :telemetry.attach_many(
        handler_id,
        [@admission_event, @stop_event, @handoff_event],
        &__MODULE__.handle_telemetry/4,
        self()
      )

    on_exit(fn -> :telemetry.detach(handler_id) end)
  end
end
