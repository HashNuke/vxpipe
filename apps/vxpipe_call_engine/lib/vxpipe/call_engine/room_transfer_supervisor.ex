defmodule Vxpipe.CallEngine.RoomTransferSupervisor do
  @moduledoc false

  alias Vxpipe.CallEngine.RoomAuthority.ParticipantTransfer
  alias Vxpipe.CallEngine.RoomAuthority.ParticipantTransfer.Phase
  alias Vxpipe.CallEngine.RoomAuthority.ParticipantTransfer.Runtime
  alias Vxpipe.CallEngine.ResolvedCallPlan.Participant
  alias Vxpipe.CallEngine.{RoomAuthority.Startup}
  alias Vxpipe.CallEngine.Tool.ParticipantTransfer.Request

  @maximum_tasks_per_room 4
  @recovery_timeout_ms 750

  def start_link(options) do
    incarnation_id = Keyword.fetch!(options, :incarnation_id)

    Task.Supervisor.start_link(
      name: via(incarnation_id),
      max_children: @maximum_tasks_per_room
    )
  end

  def child_spec(options) do
    %{
      id: {__MODULE__, Keyword.fetch!(options, :incarnation_id)},
      start: {__MODULE__, :start_link, [options]},
      type: :supervisor
    }
  end

  @spec prepare(
          String.t(),
          Request.t(),
          Runtime.t(),
          Participant.t(),
          boolean(),
          %{
            required(:attempt_id) => String.t(),
            required(:deadline_ms) => integer(),
            optional(:retiring_destination) => Vxpipe.CallEngine.ParticipantSupervisor.ref() | nil
          }
        ) ::
          {:ok, Task.t()} | {:error, :unavailable}
  def prepare(
        incarnation_id,
        %Request{} = request,
        %Runtime{} = runtime,
        %Participant{} = destination,
        first_activation?,
        %{attempt_id: attempt_id, deadline_ms: deadline_ms} = attempt
      )
      when is_boolean(first_activation?) and is_integer(deadline_ms) do
    scope = %{
      authority: self(),
      incarnation_id: incarnation_id,
      attempt_id: attempt_id,
      deadline_ms: deadline_ms,
      audience_request: request
    }

    task =
      Task.Supervisor.async_nolink(via(incarnation_id), fn ->
        Phase.run(scope, fn ->
          with :ok <-
                 Vxpipe.CallEngine.Guardrails.TransferAdmission.check_keypad(
                   request,
                   runtime.plan,
                   deadline_ms
                 ),
               :ok <- await_retirement(Map.get(attempt, :retiring_destination), deadline_ms) do
            ParticipantTransfer.DestinationPreparer.prepare(
              request,
              runtime,
              destination,
              first_activation?,
              deadline_ms
            )
          end
        end)
      end)

    send(task.pid, {:vxpipe_transfer_phase_start, task.ref})

    {:ok, task}
  catch
    :exit, _reason -> {:error, :unavailable}
  end

  # A keypad return can arrive before the previous transfer tool has retired its agent.
  defp await_retirement(nil, _deadline), do: :ok

  defp await_retirement(participant, deadline) do
    case GenServer.whereis(participant) do
      nil -> :ok
      pid -> await_down(pid, deadline)
    end
  end

  defp await_down(pid, deadline) do
    monitor = Process.monitor(pid)

    receive do
      {:DOWN, ^monitor, :process, ^pid, _} -> :ok
    after
      max(deadline - System.monotonic_time(:millisecond), 0) ->
        Process.demonitor(monitor, [:flush])
        {:error, :deadline_elapsed}
    end
  end

  @spec terminate(String.t(), pid()) :: :ok | {:error, :unavailable}
  def terminate(incarnation_id, task) when is_pid(task) do
    case Task.Supervisor.terminate_child(via(incarnation_id), task) do
      :ok -> Vxpipe.CallEngine.Telemetry.transfer_worker_stop(:cancelled)
      {:error, :not_found} -> :ok
    end
  catch
    :exit, _reason -> {:error, :unavailable}
  end

  def handoff(incarnation_id, work) when is_function(work, 0) do
    Task.Supervisor.async(via(incarnation_id), work)
  end

  def retire_participant(incarnation_id, participant) do
    case Task.Supervisor.start_child(via(incarnation_id), fn ->
           Vxpipe.CallEngine.RoomParticipantSupervisor.stop_participant(
             incarnation_id,
             participant
           )
         end) do
      {:ok, _task} -> :ok
      {:error, _unavailable} -> force_retirement(participant)
    end
  catch
    :exit, _reason -> force_retirement(participant)
  end

  defp force_retirement(participant) do
    case GenServer.whereis(participant) do
      nil -> :ok
      pid -> Process.exit(pid, :kill)
    end

    :ok
  end

  def recover(pending, %Runtime{} = runtime, restore_speech?, participant)
      when is_boolean(restore_speech?) do
    deadline =
      System.monotonic_time(:millisecond) + @recovery_timeout_ms

    scope = %{
      authority: self(),
      incarnation_id: pending.request.incarnation_id,
      attempt_id: pending.attempt_id,
      deadline_ms: deadline
    }

    task =
      Task.Supervisor.async_nolink(via(scope.incarnation_id), fn ->
        Phase.run(scope, fn ->
          with {:ok, source_text_to_speech} <-
                 recovery_speech(runtime, pending.request, restore_speech?),
               {:ok, capability} <-
                 Startup.prepare_text_to_speech(
                   source_text_to_speech,
                   pending.request.source_participant_id,
                   scope.incarnation_id,
                   scope.authority,
                   participant
                 ) do
            {:handoff, :recover, %{request: pending.request, text_to_speech: capability}}
          end
        end)
      end)

    send(task.pid, {:vxpipe_transfer_phase_start, task.ref})
    {:ok, task, deadline}
  catch
    :exit, _reason -> {:error, :unavailable}
  end

  defp recovery_speech(_runtime, _request, false), do: {:ok, nil}

  defp recovery_speech(runtime, request, true),
    do: Runtime.source_text_to_speech(runtime, request)

  defp via(incarnation_id) do
    Vxpipe.CallEngine.ProcessNames.name({:transfer_supervisor, incarnation_id})
  end
end
