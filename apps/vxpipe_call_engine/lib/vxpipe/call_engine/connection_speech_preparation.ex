defmodule Vxpipe.CallEngine.ConnectionSpeechPreparation do
  @moduledoc false

  alias Vxpipe.CallEngine.PlanStartup

  @supervisor Vxpipe.CallEngine.ReadinessTaskSupervisor

  def select(participant_id, state) do
    planned_connection_runtime(
      participant_id,
      state.participant_transfer_runtime,
      Map.get(state.participant_supervisors, participant_id)
    )
  end

  defp planned_connection_runtime(_participant_id, nil, _owner), do: nil

  defp planned_connection_runtime(participant_id, runtime, owner) do
    plan = runtime.plan

    case Enum.find(Map.values(plan.participants), &(&1.participant_id == participant_id)) do
      %{kind: :human} = participant ->
        # Every new speech process resolves current tenant credentials. Established
        # processes retain their activation snapshot through the :ready branch above.
        if participant.capabilities.speech_to_text != nil,
          do: {:planned, runtime, participant, owner}

      _other ->
        nil
    end
  end

  def run(plan, participant, options, timeout) when is_integer(timeout) and timeout > 0 do
    task =
      Task.Supervisor.async(@supervisor, fn ->
        PlanStartup.connection_speech_to_text(plan, participant, options)
      end)

    case Task.yield(task, timeout) do
      {:ok, result} ->
        result

      _failed_or_expired ->
        _ = Task.shutdown(task, :brutal_kill)
        {:error, :unavailable}
    end
  catch
    :exit, _reason -> {:error, :unavailable}
  end

  def run(_plan, _participant, _options, _timeout), do: {:error, :unavailable}
end
