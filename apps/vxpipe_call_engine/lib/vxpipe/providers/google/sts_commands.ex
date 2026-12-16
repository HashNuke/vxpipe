defmodule Vxpipe.Providers.Google.STSCommands do
  @moduledoc "Ordered native Google input and engine-owned opening commands."

  alias Vxpipe.CallEngine.Speech.Event
  alias Vxpipe.Providers.Google.{STS, STSInput, STSOpening, STSResumption}

  def execute(command, %{response_start?: true, resuming?: true} = state)
      when is_tuple(command) and
             elem(command, 0) in [
               :push_audio,
               :push_text,
               :begin_opening,
               :platform_event,
               :input_activity,
               :tool_result
             ],
      do: {:reply, {:error, :busy}, state}

  def execute({:push_audio, audio}, %{ready?: true} = state) do
    with {:ok, _encoded} <- STS.encode_audio(audio),
         :ok <- state.wire_module.send_audio(state.wire, audio) do
      {:reply, :ok, STSResumption.accept_audio(state, audio)}
    else
      {:error, :invalid_audio} -> {:reply, {:error, :session_failed}, state}
      _failure -> {:stop, {:shutdown, :session_failed}, {:error, :session_failed}, state}
    end
  end

  def execute({:push_audio, _audio}, state),
    do: {:reply, {:error, :session_failed}, state}

  def execute({kind, reference, input}, %{ready?: true} = state)
      when kind in [:begin_opening, :platform_event] do
    turn = make_ref()

    with true <- ready?(state, kind),
         {:ok, cue, fixed} <- prepare(kind, input),
         :ok <- state.wire_module.send_text(state.wire, cue),
         :ok <-
           Event.emit(state.channel, :input_submitted,
             request_ref: reference,
             provenance: :provider_reported
           ),
         :ok <- engine_started(state, reference, turn, kind) do
      next =
        %{
          STSResumption.begin_turn(state)
          | input_turn: turn,
            input_text: nil,
            input_ended?: true,
            fixed_opening: fixed
        }

      next = if kind == :platform_event, do: STSInput.remember(next, input), else: next

      {:reply, :ok, STSResumption.await_model_activity(next)}
    else
      false -> {:reply, {:error, :busy}, state}
      {:error, :invalid_opening} -> {:reply, {:error, :invalid_opening}, state}
      _failure -> {:stop, {:shutdown, :session_failed}, {:error, :session_failed}, state}
    end
  end

  def execute({kind, _reference, _input}, state) when kind in [:begin_opening, :platform_event],
    do: {:reply, {:error, :session_failed}, state}

  def execute({:push_text, reference, text}, %{ready?: true} = state) do
    turn = make_ref()

    with {:ok, _encoded} <- STS.encode_text(text),
         :ok <- state.wire_module.send_text(state.wire, text),
         :ok <-
           Event.emit(state.channel, :input_submitted,
             request_ref: reference,
             provenance: :provider_reported
           ),
         {:ok, state} <-
           STSInput.open_text_turn(%{
             STSResumption.begin_turn(state)
             | input_turn: turn,
               input_text: text
           }) do
      {:reply, :ok, STSResumption.await_model_activity(state)}
    else
      {:error, :invalid_text} -> {:reply, {:error, :invalid_text}, state}
      _failure -> {:stop, {:shutdown, :session_failed}, {:error, :session_failed}, state}
    end
  end

  def execute({:push_text, _reference, _text}, state),
    do: {:reply, {:error, :session_failed}, state}

  def execute(
        {:input_activity, _boundary},
        %{config: %{turn_control: "provider"}} = state
      ),
      do: {:reply, {:error, :unsupported_operation}, state}

  def execute(
        {:input_activity, :started},
        %{ready?: true, caller: %{ended?: false}} = state
      ),
      do: {:reply, :ok, state}

  def execute({:input_activity, :ended}, %{ready?: true, caller: nil} = state),
    do: {:reply, :ok, state}

  def execute(
        {:input_activity, :ended},
        %{ready?: true, caller: %{ended?: true}} = state
      ),
      do: {:reply, :ok, state}

  def execute({:input_activity, boundary}, %{ready?: true} = state)
      when boundary in [:started, :ended] do
    with :ok <- state.wire_module.send_activity(state.wire, boundary),
         {:ok, state} <- STSInput.activity_boundary(boundary, state) do
      {:reply, :ok, STSResumption.await_model_activity(state)}
    else
      _failure -> {:stop, {:shutdown, :session_failed}, {:error, :session_failed}, state}
    end
  end

  def execute({:input_activity, _boundary}, state),
    do: {:reply, {:error, :session_failed}, state}

  def execute({:tool_result, call, result}, state) do
    case Map.fetch(state.pending_tools, call) do
      {:ok, %{id: id, name: name}} ->
        with {:ok, payload} <- STS.encode_tool_result(id, name, result),
             :ok <- state.wire_module.send_control(state.wire, payload) do
          {:reply, :ok,
           %{state | pending_tools: Map.delete(state.pending_tools, call)}
           |> STSResumption.model_work()
           |> STSResumption.await_model_activity()}
        else
          _failure -> {:reply, {:error, :invalid_tool_result}, state}
        end

      :error ->
        {:reply, {:error, :stale_request}, state}
    end
  end

  defp ready?(state, :platform_event), do: STSResumption.platform_ready?(state)
  defp ready?(state, :begin_opening), do: STSResumption.input_quiescent?(state)

  defp prepare(:begin_opening, opening), do: STSOpening.prepare(opening)
  defp prepare(:platform_event, event), do: {:ok, event.content, nil}

  defp engine_started(%{response_start?: true}, _reference, _turn, _kind), do: :ok

  defp engine_started(state, reference, turn, kind) do
    start = if kind == :platform_event, do: :platform_started, else: :opening_started
    Event.emit(state.channel, start, request_ref: reference, turn_ref: turn)
  end
end
