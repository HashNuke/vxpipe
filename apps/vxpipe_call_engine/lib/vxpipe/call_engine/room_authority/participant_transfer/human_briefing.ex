defmodule Vxpipe.CallEngine.RoomAuthority.ParticipantTransfer.HumanBriefing do
  @moduledoc false

  alias Vxpipe.CallEngine.Archive.Recorder
  alias Vxpipe.CallEngine.{BriefingTaskSupervisor, CallVariables}
  alias Vxpipe.CallEngine.Flow.BriefingTemplate
  alias Vxpipe.CallEngine.Capability.TextToSpeech
  alias Vxpipe.CallEngine.{Id, Telemetry, TextToSpeechRequest}
  alias Vxpipe.CallEngine.RoomAuthority.ParticipantTransfer.{HumanPreparation, Pending}
  alias Vxpipe.CallEngine.RoomAuthority.{Startup, State}

  @render_timeout_ms 250
  @heap_words 500_000
  @press_1_instruction "Please press 1 to connect the call"

  @spec start(Pending.t(), HumanPreparation.t(), map(), State.t()) ::
          {:ok, TextToSpeechRequest.t(), State.t()} | {:error, :unavailable, State.t()}
  def start(
        %Pending{} = pending,
        %HumanPreparation{} = preparation,
        connection,
        %State{} = state
      ) do
    {text, state} = text(pending.request, preparation.destination.participant, state)

    request = %TextToSpeechRequest{
      tenant_id: pending.request.tenant_id,
      room_id: pending.request.room_id,
      incarnation_id: pending.request.incarnation_id,
      participant_id: pending.request.destination_participant_id,
      source_participant_id: pending.request.destination_participant_id,
      connection_id: connection.attach_command.connection_id,
      command_id: pending.request.command_id,
      correlation_id: pending.request.correlation_id,
      output_id: Id.generate(:event),
      output_sink: connection.output_sink,
      purpose: :transfer_briefing,
      source_policy: %{},
      text: text
    }

    case TextToSpeech.synthesize(preparation.text_to_speech.pid, request) do
      :ok -> {:ok, request, state}
      {:error, _reason} -> {:error, :unavailable, state}
    end
  end

  @spec matches?(Pending.t(), pid(), TextToSpeechRequest.t()) :: boolean()
  def matches?(
        %Pending{preparation: %HumanPreparation{} = preparation, briefing_request: expected},
        capability,
        %TextToSpeechRequest{} = request
      ) do
    preparation.text_to_speech != nil and
      preparation.text_to_speech.pid == capability and expected == request
  end

  def matches?(%Pending{}, _capability, %TextToSpeechRequest{}), do: false

  @spec complete(Pending.t(), State.t()) :: Pending.t()
  def complete(%Pending{} = pending, %State{} = state) do
    pending = stop_timing(pending, :ok)
    _ = Startup.discard_text_to_speech(pending.preparation.text_to_speech, state)
    preparation = %{pending.preparation | text_to_speech: nil}

    %{
      pending
      | preparation: preparation,
        briefing: :completed,
        briefing_request: nil,
        acceptance_started_at: Telemetry.started_at()
    }
  end

  def stop_timing(%Pending{} = pending, outcome) do
    for {phase, started_at} <- [
          briefing: pending.briefing_started_at,
          acceptance: pending.acceptance_started_at
        ],
        is_integer(started_at) do
      Telemetry.transfer_phase_stop(started_at, phase, outcome)
    end

    %{pending | briefing_started_at: nil, acceptance_started_at: nil}
  end

  defp text(request, participant, state) do
    {notice, state} =
      case render(participant, request.incarnation_id) do
        {:ok, notice} ->
          {notice, state}

        {:error, reason} ->
          recorder =
            Recorder.internal_fact(state.archive_recorder, :private_briefing_failed,
              id: Id.generate(:event),
              occurred_at: DateTime.utc_now(:millisecond),
              participant_id: participant.participant_id,
              command_id: request.command_id,
              correlation_id: request.correlation_id,
              payload: %{reason: reason}
            )

          {nil, %{state | archive_recorder: recorder}}
      end

    parts = [request.reason, notice, instruction(participant.connection)]
    {parts |> Enum.reject(&(&1 in [nil, ""])) |> Enum.join(" "), state}
  end

  defp instruction(%{service: service, mode: :dial}) when is_binary(service),
    do: @press_1_instruction

  defp instruction(_connection), do: nil

  defp render(%{briefing_template: nil}, _incarnation), do: {:ok, ""}

  defp render(%{briefing_template: template}, incarnation) do
    task =
      Task.Supervisor.async_nolink(BriefingTaskSupervisor, fn ->
        Process.flag(:max_heap_size, %{size: @heap_words, kill: true, error_logger: false})
        values = CallVariables.briefing_values(CallVariables.whereis(incarnation))
        BriefingTemplate.render(template, values)
      end)

    case Task.yield(task, @render_timeout_ms) do
      {:ok, result} ->
        result

      {:exit, _reason} ->
        {:error, :render_failed}

      nil ->
        Task.shutdown(task, :brutal_kill)
        {:error, :timeout}
    end
  catch
    :exit, _ -> {:error, :render_failed}
  end
end
