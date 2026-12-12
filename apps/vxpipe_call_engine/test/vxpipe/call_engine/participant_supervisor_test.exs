defmodule Vxpipe.CallEngine.ParticipantSupervisorTest do
  use ExUnit.Case, async: false

  alias Vxpipe.CallEngine.AgentActivationSupervisor
  alias Vxpipe.CallEngine.Command.JoinParticipant
  alias Vxpipe.CallEngine.ParticipantCapabilitySupervisor, as: Speech
  alias Vxpipe.CallEngine.ResolvedCallPlan.ToolBinding
  alias Vxpipe.CallEngine.RoomParticipantSupervisor
  alias Vxpipe.CallEngine.Usage.ProviderContext
  alias Vxpipe.CallEngine.{TestAgentRuntimeModelProvider, TestAgentTool}

  test "an agent participant owns its configured activation subtree" do
    incarnation_id = unique_id("rinc")
    activation_id = unique_id("activation")
    participant_id = unique_id("agent")

    _room_participants =
      start_supervised!({RoomParticipantSupervisor, incarnation_id: incarnation_id})

    assert {:ok, command} =
             JoinParticipant.new(
               tenant_id: "tenant-test",
               actor_id: "actor-test",
               room_id: unique_id("room"),
               participant_id: participant_id,
               role: :agent,
               deadline: DateTime.add(DateTime.utc_now(), 5, :second)
             )

    assert {:ok, participant_supervisor, participant} =
             RoomParticipantSupervisor.start_participant(
               incarnation_id,
               command,
               agent_activation: activation_options(activation_id, participant_id)
             )

    assert participant.participant_id == participant_id

    refute is_pid(participant_supervisor)

    assert {:ok, ^participant_supervisor, ^participant} =
             Vxpipe.CallEngine.ParticipantSupervisor.lookup(
               "tenant-test",
               command.room_id,
               participant_id
             )

    assert [{activation_supervisor, _value}] =
             Registry.lookup(
               Vxpipe.CallEngine.RoomRegistry,
               {:agent_activation, activation_id, :supervisor}
             )

    assert is_pid(AgentActivationSupervisor.whereis_child(activation_id, :session))

    owner = self()

    assert {:ok, _task} =
             Speech.start_child(
               participant_supervisor,
               {Task,
                fn ->
                  Process.flag(:trap_exit, true)
                  send(owner, :ready)

                  receive do
                    {:EXIT, _, :shutdown} ->
                      send(
                        owner,
                        {:activation_at_shutdown,
                         AgentActivationSupervisor.whereis_child(activation_id, :session)}
                      )
                  end
                end}
             )

    assert_receive :ready

    participant_pid = GenServer.whereis(participant_supervisor)
    participant_monitor = Process.monitor(participant_pid)
    activation_monitor = Process.monitor(activation_supervisor)

    assert :ok =
             RoomParticipantSupervisor.stop_participant(
               incarnation_id,
               participant_supervisor
             )

    assert_receive {:activation_at_shutdown, session} when is_pid(session)
    assert_receive {:DOWN, ^participant_monitor, :process, ^participant_pid, :shutdown}
    assert_receive {:DOWN, ^activation_monitor, :process, ^activation_supervisor, :shutdown}

    assert {:ok, human_command} =
             JoinParticipant.new(
               tenant_id: "tenant-test",
               actor_id: "actor-test",
               room_id: command.room_id,
               participant_id: unique_id("human"),
               role: :human,
               deadline: DateTime.add(DateTime.utc_now(), 5, :second)
             )

    assert {:ok, _human_supervisor, _human} =
             RoomParticipantSupervisor.start_participant(incarnation_id, human_command)
  end

  test "prepared human speech is isolated and bound to the exact participant" do
    incarnation = unique_id("rinc")
    start_supervised!({RoomParticipantSupervisor, incarnation_id: incarnation})
    command = join_command(unique_id("room"), unique_id("human"), :human)
    assert {:ok, old, _} = RoomParticipantSupervisor.start_participant(incarnation, command)

    supervisor =
      GenServer.whereis(Vxpipe.CallEngine.ParticipantSupervisor.capabilities(old))

    child = {Agent, fn -> :ready end}
    assert {:ok, pid} = Speech.start_child(old, child)
    monitor = Process.monitor(pid)
    Process.exit(pid, :kill)
    assert_receive {:DOWN, ^monitor, :process, ^pid, :killed}
    assert :ok = Speech.stop_child(old, pid)
    assert [] = DynamicSupervisor.which_children(supervisor)
    assert :ok = RoomParticipantSupervisor.stop_participant(incarnation, old)
    assert {:ok, new, _} = RoomParticipantSupervisor.start_participant(incarnation, command)
    assert {:ok, replacement} = Speech.start_child(new, child)
    assert {:error, :participant_unavailable} = Speech.start_child(old, child)
    assert {:error, :participant_unavailable} = Speech.start_child(nil, child)
    assert :ok = Speech.stop_child(old, replacement)
    assert :ready = Agent.get(replacement, & &1)
    assert :ok = Speech.stop_child(new, replacement)
    assert :ok = Speech.stop_child(new, replacement)
  end

  test "speech stops without a parent tree never terminate another child" do
    incarnation = unique_id("rinc")
    start_supervised!({RoomParticipantSupervisor, incarnation_id: incarnation})
    command = join_command(unique_id("room"), unique_id("agent"), :agent)
    assert {:ok, owner, _} = RoomParticipantSupervisor.start_participant(incarnation, command)
    assert {:ok, unrelated} = Speech.start_child(owner, {Agent, fn -> :unrelated end})
    monitor = Process.monitor(unrelated)

    assert :ok = Speech.stop_text_to_speech(unrelated)
    assert :ok = Speech.stop_speech_to_speech(unrelated)
    assert :ok = Speech.stop_speech_to_text(unrelated)

    refute_received {:DOWN, ^monitor, :process, ^unrelated, _}
    assert :unrelated = Agent.get(unrelated, & &1)
    assert :ok = RoomParticipantSupervisor.stop_participant(incarnation, owner)
  end

  test "an exhausted agent activation ends only its participant subtree" do
    incarnation_id = unique_id("rinc")
    activation_id = unique_id("activation")
    participant_id = unique_id("agent")

    _room_participants =
      start_supervised!({RoomParticipantSupervisor, incarnation_id: incarnation_id})

    command = join_command(unique_id("room"), participant_id, :agent)

    assert {:ok, participant_supervisor, _participant} =
             RoomParticipantSupervisor.start_participant(
               incarnation_id,
               command,
               agent_activation: activation_options(activation_id, participant_id)
             )

    assert [{activation_supervisor, _value}] =
             Registry.lookup(
               Vxpipe.CallEngine.RoomRegistry,
               {:agent_activation, activation_id, :supervisor}
             )

    first = AgentActivationSupervisor.children(activation_supervisor)
    first_monitors = monitor_children(first)
    Process.exit(Map.fetch!(first, :session), :kill)
    assert_children_stopped(first_monitors)

    _ = :sys.get_state(activation_supervisor)

    second = AgentActivationSupervisor.children(activation_supervisor)

    assert Enum.all?(second, fn {role, pid} ->
             is_pid(pid) and pid != Map.fetch!(first, role)
           end)

    participant_pid = GenServer.whereis(participant_supervisor)
    participant_monitor = Process.monitor(participant_pid)
    Process.exit(Map.fetch!(second, :session), :kill)

    assert_receive {:DOWN, ^participant_monitor, :process, ^participant_pid, _reason},
                   1_000

    human_command = join_command(command.room_id, unique_id("human"), :human)

    assert {:ok, _human_supervisor, _human} =
             RoomParticipantSupervisor.start_participant(incarnation_id, human_command)
  end

  defp activation_options(activation_id, participant_id) do
    assert {:ok, usage_provider} =
             ProviderContext.new(
               name: "test",
               integration_id: "test-model",
               model: "test:scripted"
             )

    [
      runtime: :agent_runtime,
      activation_id: activation_id,
      agent_participant_id: participant_id,
      call_id: unique_id("call"),
      owner: self(),
      system_prompt: "Use the selected action.",
      tools: %{
        "test_agent_tool" => %ToolBinding{
          name: "test_agent_tool",
          type: :host,
          conversation_mode: :blocking,
          action: TestAgentTool,
          remote: nil
        }
      },
      variable_binding: nil,
      model_provider: TestAgentRuntimeModelProvider,
      model: %{model: "test:scripted", owner: self()},
      provider: :test,
      usage_provider: usage_provider,
      tool_invocation_timeout_ms: 1_000,
      maximum_tool_invocations: 2,
      maximum_completed_requests: 4,
      maximum_output_bytes: 65_536,
      maximum_pending_requests: 2,
      maximum_tool_result_bytes: 4_096,
      request_timeout_ms: 1_000
    ]
  end

  defp join_command(room_id, participant_id, role) do
    assert {:ok, command} =
             JoinParticipant.new(
               tenant_id: "tenant-test",
               actor_id: "actor-test",
               room_id: room_id,
               participant_id: participant_id,
               role: role,
               deadline: DateTime.add(DateTime.utc_now(), 5, :second)
             )

    command
  end

  defp unique_id(prefix) do
    "#{prefix}-#{System.unique_integer([:positive, :monotonic])}"
  end

  defp monitor_children(children) do
    Map.new(children, fn {role, pid} -> {role, {pid, Process.monitor(pid)}} end)
  end

  defp assert_children_stopped(monitors) do
    Enum.each(monitors, fn {_role, {pid, monitor}} ->
      assert_receive {:DOWN, ^monitor, :process, ^pid, _reason}, 1_000
    end)
  end
end
