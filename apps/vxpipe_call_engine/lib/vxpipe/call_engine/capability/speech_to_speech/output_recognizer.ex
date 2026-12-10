defmodule Vxpipe.CallEngine.Capability.SpeechToSpeech.OutputRecognizer do
  @moduledoc false

  alias Vxpipe.CallEngine.Speech.{Descriptor, Session}

  @max_output_stt_restart_attempts 10
  @output_stt_retry_ms 200

  def start(%{output_stt_options: {nil, _scope, _private}} = state),
    do: {:ok, %{state | output_stt: nil}}

  def start(%{output_stt_options: {{module, opts}, scope, private}} = state)
      when not is_nil(scope) do
    with {:ok, descriptor} <- module.configure(opts),
         :ok <- Descriptor.validate(descriptor),
         true <- descriptor.kind == :stt and descriptor.finite_input?,
         true <- function_exported?(module, :finish_input, 1) do
      allocate(state, module, opts, scope, private)
    else
      _ -> {:error, :unsupported_finite_input}
    end
  end

  def start(state), do: {:ok, %{state | output_stt: nil}}

  def finish_input(%{output_stt: nil}), do: :ok
  def finish_input(%{active_output: %{stt_text: :failed}}), do: :ok

  def finish_input(%{
        output_stt: %{provider: {module, _}, session: session, ready?: true}
      }) do
    case Session.provider(session) do
      provider when is_pid(provider) ->
        try do
          apply(module, :finish_input, [provider])
        catch
          _, _ -> {:error, :unavailable}
        end

      _missing ->
        {:error, :unavailable}
    end
  end

  def finish_input(_state), do: :ok

  def notify_output_stt_unavailable(state, reason) do
    send(state.owner, {:vxpipe_sts_output_stt_unavailable, self(), reason})
    :ok
  end

  def close_output_stt(%{output_stt: nil}), do: :ok
  def close_output_stt(%{output_stt: %{session: nil}}), do: :ok
  def close_output_stt(%{output_stt: %{session: session}}), do: Session.close(session)

  def restart_output_stt(%{output_stt: nil} = state), do: state

  def restart_output_stt(%{output_stt: %{recovery_failed?: true}} = state), do: state

  # Starts a replacement recognition session, serializing attempts so retired
  # scope entries (which count toward the scope limit until their trees die)
  # can never pile up behind a flood of failing pushes.
  def restart_output_stt(state) do
    previous = state.output_stt
    _ = close_output_stt(state)
    previous = %{previous | session: nil, ready?: false, pending_text: nil}

    if previous.restart_attempts >= @max_output_stt_restart_attempts do
      fail_output_stt_recovery(%{state | output_stt: previous})
    else
      replace_output_stt(state, %{previous | restart_attempts: previous.restart_attempts + 1})
    end
  end

  defp replace_output_stt(state, previous) do
    case start(%{state | output_stt: nil}) do
      {:ok, %{output_stt: nil} = state} ->
        %{state | output_stt: previous}

      {:ok, state} ->
        %{state | output_stt: carry_stt_counters(state.output_stt, previous)}

      {:error, _reason} ->
        schedule_output_stt_retry(%{state | output_stt: previous})
    end
  end

  defp carry_stt_counters(fresh, previous) do
    %{
      fresh
      | pending_audio: Map.get(previous, :pending_audio, []),
        fed_chunks: Map.get(previous, :fed_chunks, 0),
        dropped_chunks:
          Map.get(previous, :dropped_chunks, 0) + Map.get(fresh, :dropped_chunks, 0),
        restart_attempts: previous.restart_attempts,
        retry_scheduled?: false
    }
  end

  def schedule_output_stt_retry(%{output_stt: nil} = state), do: state

  def schedule_output_stt_retry(%{output_stt: %{recovery_failed?: true}} = state), do: state

  def schedule_output_stt_retry(state) do
    attempts = Map.get(state.output_stt, :restart_attempts, 0)

    if attempts >= @max_output_stt_restart_attempts do
      fail_output_stt_recovery(state)
    else
      if Map.get(state.output_stt, :retry_scheduled?, false) do
        state
      else
        _ = Process.send_after(self(), :vxpipe_retry_output_stt_start, @output_stt_retry_ms)
        %{state | output_stt: Map.put(state.output_stt, :retry_scheduled?, true)}
      end
    end
  end

  defp fail_output_stt_recovery(state) do
    _ = notify_output_stt_unavailable(state, :restart_failed)
    send(self(), :vxpipe_output_stt_recovery_failed)
    %{state | output_stt: %{state.output_stt | recovery_failed?: true, ready?: false}}
  end

  def drop_stt_buffer(%{output_stt: nil} = state), do: state

  def drop_stt_buffer(%{output_stt: %{pending_audio: []}} = state), do: state

  def drop_stt_buffer(%{output_stt: %{pending_audio: pending} = stt} = state) do
    %{
      state
      | output_stt: %{
          stt
          | pending_audio: [],
            dropped_chunks: stt.dropped_chunks + length(pending)
        }
    }
  end

  defp allocate(state, module, opts, scope, private) do
    session_options = [
      owner: self(),
      consumer: self(),
      provider: module,
      options: opts,
      private: private,
      usage: false
    ]

    case Session.start(scope, session_options) do
      {:ok, session, :starting} ->
        {:ok,
         %{
           state
           | output_stt: %{
               provider: {module, opts},
               session: session,
               descriptor: nil,
               ready?: false,
               pending_text: nil,
               pending_audio: [],
               fed_chunks: 0,
               dropped_chunks: 0,
               restarts: 0,
               restart_attempts: 0,
               retry_scheduled?: false,
               recovery_failed?: false
             }
         }}

      {:error, _reason} = error ->
        error
    end
  end
end
