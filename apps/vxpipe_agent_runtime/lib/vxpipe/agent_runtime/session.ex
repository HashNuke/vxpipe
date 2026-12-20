defmodule Vxpipe.AgentRuntime.Session do
  @moduledoc "A supervised, single-request agent conversation boundary."

  use GenServer

  alias Vxpipe.AgentRuntime.{
    Conversation,
    Event,
    Input,
    Message,
    Readiness,
    Request,
    Result,
    Session.OutstandingOutputs,
    Session.RequestWorker,
    SessionConfiguration,
    ToolRegistry
  }

  @derive {Inspect, only: [:status]}
  defstruct [
    :configuration,
    :readiness,
    :conversation,
    :active_task,
    :active_token,
    :caller,
    :correlation,
    :request_timer,
    :termination_reason,
    :active_base_entries,
    outstanding: %{},
    status: :idle,
    submission_phase: :idle,
    cancel_callers: []
  ]

  @type server :: GenServer.server()
  @maximum_recorded_assistant_bytes 64 * 1_024

  @doc "Pins compactor instructions and reply recovery policy into the restartable child specification."
  def child_spec(options) do
    case SessionConfiguration.pin_compaction(options) do
      {:ok, pinned} -> super(pinned)
      {:error, _reason} -> raise ArgumentError, "invalid agent session compaction configuration"
    end
  end

  @spec start_link(keyword()) :: GenServer.on_start()
  def start_link(options) when is_list(options) do
    genserver_options = Keyword.take(options, [:name])
    session_options = Keyword.delete(options, :name)
    GenServer.start_link(__MODULE__, session_options, genserver_options)
  end

  @spec request(server(), String.t() | Input.t(), map(), timeout()) ::
          {:ok, Result.t()} | {:error, atom()}
  def request(server, input, correlation, timeout \\ :infinity) do
    GenServer.call(server, {:request, :caller, input, correlation}, timeout)
  end

  @doc """
  Revalidates host permission at session admission for a caller or private reply.
  An optional host observer receives the admitted caller correlation and
  its own opaque token before model work starts. Private replies are excluded.
  """
  @spec request_guarded(
          server(),
          :caller | :private,
          String.t()
          | Input.t()
          | {:feedback, String.t(), String.t()}
          | {:feedback, String.t(), String.t(), nil | (-> term())},
          map(),
          (-> boolean()),
          timeout(),
          {pid(), term()} | nil
        ) :: {:ok, Result.t()} | {:error, atom()}
  def request_guarded(server, kind, input, correlation, permitted?, timeout, observer \\ nil)
      when kind in [:caller, :private] and is_function(permitted?, 0) and
             (is_nil(observer) or
                (is_tuple(observer) and tuple_size(observer) == 2 and is_pid(elem(observer, 0)))) do
    GenServer.call(
      server,
      {:request_guarded, kind, input, correlation, permitted?, observer},
      timeout
    )
  catch
    :exit, _reason -> {:error, :unavailable}
  end

  @spec continue(server(), String.t() | Input.t(), map(), timeout(), :standard | :reply_only) ::
          {:ok, Result.t()} | {:error, atom()}
  def continue(server, input, correlation, timeout \\ :infinity, mode \\ :standard)
      when mode in [:standard, :reply_only] do
    kind = if mode == :reply_only, do: {:engine, mode}, else: :engine
    GenServer.call(server, {:request, kind, input, correlation}, timeout)
  end

  @doc """
  Consumes a private tool result with one bounded retry of its initial model attempt.
  A reply-only result keeps the same history and settlement rules, but grants no
  tools to this request, including any repair or retry.
  """
  @spec continue_tool_result(server(), String.t(), map(), timeout(), :standard | :reply_only) ::
          {:ok, Result.t()} | {:error, atom()}
  def continue_tool_result(server, input, correlation, timeout, mode \\ :standard)
      when mode in [:standard, :reply_only] do
    GenServer.call(server, {:request, {:tool_result, mode}, input, correlation}, timeout)
  catch
    :exit, _reason -> {:error, :unavailable}
  end

  @doc "Runs a private tool-free model reply for rejected input without retaining it."
  @spec request_private(server(), String.t(), map(), timeout()) ::
          {:ok, Result.t()} | {:error, atom()}
  def request_private(server, input, correlation, timeout \\ :infinity)
      when is_binary(input) and is_map(correlation) do
    GenServer.call(server, {:request_private, input, correlation, nil, nil}, timeout)
  catch
    :exit, _reason -> {:error, :unavailable}
  end

  @doc """
  Retains a trusted engine observation without starting model generation.

  A nonempty durable correlation makes repeated delivery idempotent. Existing
  observations remain unchanged. Generation and pending host settlement must
  finish before another observation can be retained.
  """
  @spec record_engine(server(), String.t() | Input.t(), map(), timeout()) ::
          :ok | {:error, atom()}
  def record_engine(server, input, correlation, timeout \\ 5_000)

  def record_engine(server, input, correlation, timeout)
      when is_map(correlation) and map_size(correlation) > 0 do
    GenServer.call(server, {:record_engine, input, correlation}, timeout)
  end

  def record_engine(_server, _input, _correlation, _timeout),
    do: {:error, :invalid_correlation}

  @doc "Retains a private tool outcome while earlier structured speech awaits its receipt."
  @spec retain_tool_result(server(), String.t(), map()) :: :ok | {:error, atom()}
  def retain_tool_result(server, input, correlation) do
    GenServer.call(server, {:retain_tool_result, input, correlation})
  end

  @spec record_assistant(server(), String.t(), map(), timeout()) ::
          :ok | {:error, :busy | :invalid_message}
  def record_assistant(server, text, correlation, timeout \\ 5_000)

  def record_assistant(server, text, correlation, timeout)
      when is_binary(text) and is_map(correlation) do
    GenServer.call(server, {:record_assistant, text, correlation}, timeout)
  end

  def record_assistant(_server, _text, _correlation, _timeout),
    do: {:error, :invalid_message}

  @doc """
  Closes the outstanding host-settled output before the next model request.

  Supply a spoken_assistant message containing only supported delivered text,
  or nil when delivery is known zero or unknown. The host retains that evidence;
  no playback diagnostics enter conversation history. Late/duplicate settlements
  cannot append or rewrite history.
  """
  @spec settle_output(server(), map(), Message.t() | nil, timeout()) ::
          :ok | {:error, :busy | :stale_settlement | :invalid_message}
  def settle_output(server, correlation, message, timeout \\ 5_000)
      when is_map(correlation) do
    GenServer.call(server, {:settle_output, correlation, message}, timeout)
  end

  @doc false
  def recent_dialogue(server) do
    GenServer.call(server, :recent_dialogue, 500)
  catch
    :exit, _ -> {[], true}
  end

  @spec status(server()) :: :idle | :busy
  def status(server), do: GenServer.call(server, :status)

  @spec readiness(server()) ::
          {:ok, Readiness.t(), Readiness.status()} | {:error, :unavailable}
  def readiness(server) do
    GenServer.call(server, :readiness, 1_000)
  catch
    :exit, _reason -> {:error, :unavailable}
  end

  @spec cancel(server(), timeout()) :: :ok | {:error, :idle}
  def cancel(server, timeout \\ 5_000), do: GenServer.call(server, :cancel, timeout)

  @spec discard(server(), [map()], timeout()) ::
          :ok | {:error, :busy | :invalid_correlations}
  def discard(server, correlations, timeout \\ 5_000)

  def discard(server, correlations, timeout) when is_list(correlations) do
    if Enum.all?(correlations, &is_map/1) do
      GenServer.call(server, {:discard, correlations}, timeout)
    else
      {:error, :invalid_correlations}
    end
  end

  def discard(_server, _correlations, _timeout), do: {:error, :invalid_correlations}

  @spec durable?(server(), map(), timeout()) ::
          {:ok, boolean()} | {:error, :busy | :invalid_correlation}
  def durable?(server, correlation, timeout \\ 5_000)

  def durable?(server, correlation, timeout) when is_map(correlation) do
    GenServer.call(server, {:durable?, correlation}, timeout)
  end

  def durable?(_server, _correlation, _timeout), do: {:error, :invalid_correlation}

  @impl true
  def init(options) do
    Process.flag(:trap_exit, true)

    with {:ok, configuration} <- SessionConfiguration.new(options) do
      {:ok,
       %__MODULE__{
         configuration: configuration,
         readiness: Readiness.new(configuration),
         conversation:
           Conversation.new(configuration.instructions, configuration.initial_messages)
       }}
    else
      _invalid -> {:stop, :invalid_configuration}
    end
  end

  @impl true
  def handle_call(
        {:request_guarded, kind, input, correlation, permitted?, observer},
        caller,
        state
      ) do
    if permitted?.() do
      message =
        case {kind, input} do
          {:caller, input} ->
            {:request, :caller, input, correlation, observer}

          {:private, {:feedback, feedback, trigger}} ->
            {:request_private, feedback, correlation, trigger, nil}

          {:private, {:feedback, feedback, trigger, callback}} ->
            {:request_private, feedback, correlation, trigger, callback}

          {:private, feedback} ->
            {:request_private, feedback, correlation, nil, nil}
        end

      handle_call(message, caller, state)
    else
      {:reply, {:error, :input_revoked}, state}
    end
  end

  def handle_call({:request, origin, input, correlation}, caller, state),
    do: handle_call({:request, origin, input, correlation, nil}, caller, state)

  def handle_call(
        {:request, kind, input, correlation, observer},
        caller,
        %{status: :idle} = state
      ) do
    {origin, overrides} = SessionConfiguration.request_options(kind)

    cond do
      expired?(state, correlation) ->
        {:reply, {:error, :request_expired}, state}

      OutstandingOutputs.busy?(state, origin, correlation) ->
        {:reply, {:error, :busy}, state}

      true ->
        request_origin = if origin == :tool_result, do: :engine, else: origin

        with {:ok, request} <- Request.new(input, correlation, origin: request_origin) do
          state = admit_input(state, request)

          if observable?(request.origin, observer != nil) do
            {pid, token} = observer
            send(pid, {:agent_runtime_caller_admitted, correlation, token})
          end

          start_request(state, request, caller, overrides)
        else
          {:error, reason} -> {:reply, {:error, reason}, state}
        end
    end
  end

  def handle_call(
        {:request_private, input, correlation, trigger, callback},
        caller,
        %{status: :idle} = state
      )
      when is_binary(input) and is_map(correlation) do
    cond do
      expired?(state, correlation) ->
        {:reply, {:error, :request_expired}, state}

      byte_size(input) > state.configuration.maximum_model_context_bytes ->
        {:reply, {:error, :oversized}, state}

      OutstandingOutputs.busy?(state, :private, correlation) ->
        {:reply, {:error, :busy}, state}

      true ->
        with {:ok, request} <- Request.new(input, correlation, origin: :engine),
             {:ok, empty_registry} <- ToolRegistry.new([]),
             {:ok, state} <- admit_private_input(state, request) do
          start_request(state, request, caller, %{
            retry_tool_result?: false,
            transient_messages: [Message.user(request.input, :engine)],
            admission_trigger: trigger,
            on_feedback_dispatch: callback,
            tool_registry: empty_registry
          })
        else
          {:error, reason} -> {:reply, {:error, reason}, state}
        end
    end
  end

  def handle_call({:request_private, _input, _correlation, _trigger, _callback}, _caller, state) do
    {:reply, {:error, :busy}, state}
  end

  def handle_call({:request, _origin, _input, _correlation, _observer}, _caller, state) do
    {:reply, {:error, :busy}, state}
  end

  def handle_call({operation, _input, _correlation}, _caller, state)
      when operation == :record_engine and map_size(state.outstanding) > 0,
      do: {:reply, {:error, :busy}, state}

  def handle_call(
        {operation, input, correlation},
        _caller,
        %{status: :idle} = state
      )
      when operation in [:record_engine, :retain_tool_result] and is_map(correlation) and
             map_size(correlation) > 0 do
    with {:ok, request} <- Request.new(input, correlation, origin: :engine),
         true <- String.valid?(request.input) and String.trim(request.input) != "" do
      conversation =
        if Conversation.durable?(state.conversation, correlation) do
          state.conversation
        else
          Conversation.append_exchange(
            state.conversation,
            [Message.user(request.input, :engine)],
            correlation,
            :durable
          )
        end

      {:reply, :ok, %{state | conversation: conversation}}
    else
      false -> {:reply, {:error, :invalid_input}, state}
      {:error, reason} -> {:reply, {:error, reason}, state}
    end
  end

  def handle_call({operation, _input, _correlation}, _caller, state)
      when operation in [:record_engine, :retain_tool_result],
      do: {:reply, {:error, :busy}, state}

  def handle_call(
        {:record_assistant, text, correlation},
        _caller,
        %{status: :idle} = state
      ) do
    if valid_assistant_message?(text) do
      if state.configuration.history_mode == :host_settled do
        case OutstandingOutputs.open(state, correlation, nil) do
          {:ok, state} ->
            conversation =
              Conversation.append_exchange(state.conversation, [], correlation, :discardable)

            {:reply, :ok, %{state | conversation: conversation}}

          {:error, :busy} ->
            {:reply, {:error, :busy}, state}
        end
      else
        conversation =
          Conversation.append_exchange(
            state.conversation,
            [Message.assistant(text, [])],
            correlation,
            :discardable
          )

        {:reply, :ok, %{state | conversation: conversation}}
      end
    else
      {:reply, {:error, :invalid_message}, state}
    end
  end

  def handle_call({:record_assistant, _text, _correlation}, _caller, state) do
    {:reply, {:error, :busy}, state}
  end

  def handle_call(
        {:settle_output, correlation, message},
        _caller,
        state
      )
      when is_map(correlation) do
    cond do
      state.status == :busy and state.correlation == correlation ->
        # Premature receipt for the active worker's own output: stale without
        # dropping the required pending replay. The worker has not completed,
        # so no replay exists yet and the outstanding slot must stay.
        {:reply, {:error, :stale_settlement}, state}

      not Map.has_key?(state.outstanding, correlation) ->
        {:reply, {:error, :stale_settlement}, state}

      true ->
        %{replay: replay} = Map.fetch!(state.outstanding, correlation)

        if valid_settled_message?(message, state.configuration.maximum_output_bytes) do
          settled =
            Vxpipe.AgentRuntime.PendingReplyReplay.settle(replay, message)

          conversation = Conversation.settle_delivery(state.conversation, settled, correlation)

          state = %{state | conversation: conversation}
          state = OutstandingOutputs.delete(state, correlation)
          {:reply, :ok, state}
        else
          {:reply, {:error, :invalid_message}, state}
        end
    end
  end

  def handle_call(:recent_dialogue, _from, state),
    do: {:reply, Conversation.recent_dialogue(state.conversation, nil), state}

  def handle_call(:status, _caller, state), do: {:reply, state.status, state}

  def handle_call(:readiness, _caller, state) do
    status = Readiness.status(state.configuration, state.status)
    {:reply, {:ok, state.readiness, status}, state}
  end

  def handle_call({:durable?, correlation}, _caller, %{status: :idle} = state) do
    {:reply, {:ok, Conversation.durable?(state.conversation, correlation)}, state}
  end

  def handle_call({:durable?, _correlation}, _caller, state) do
    {:reply, {:error, :busy}, state}
  end

  def handle_call({:discard, correlations}, _caller, %{status: :idle} = state) do
    conversation = Conversation.discard(state.conversation, correlations)
    {:reply, :ok, %{state | conversation: conversation}}
  end

  def handle_call({:discard, _correlations}, _caller, state) do
    {:reply, {:error, :busy}, state}
  end

  def handle_call(:cancel, _caller, %{status: :idle} = state),
    do: {:reply, {:error, :idle}, state}

  def handle_call(:cancel, caller, %{submission_phase: :submitting} = state) do
    send(state.active_task.pid, :agent_runtime_abort_barrier)

    {:noreply,
     %{
       state
       | termination_reason: state.termination_reason || :cancelled,
         cancel_callers: [caller | state.cancel_callers]
     }}
  end

  def handle_call(:cancel, _caller, state) do
    {:reply, :ok, terminate_active_request(state, :cancelled)}
  end

  @impl true
  def handle_info(
        {:agent_runtime_request_event, worker, token, event_ref, kind, data},
        %{active_task: %{pid: worker}, active_token: token} = state
      )
      when kind in [
             :context_compaction_usage,
             :model_attempt_started,
             :model_attempt_failed,
             :model_usage
           ] and is_map(data) do
    if kind == :model_attempt_started and expired?(state, state.correlation) do
      {:noreply, terminate_active_request(state, :request_timeout)}
    else
      emit(state.configuration.event_destination, Event.new(kind, state.correlation, data))
      send(worker, {:agent_runtime_request_event_emitted, token, event_ref})
      {:noreply, state}
    end
  end

  def handle_info(
        {:agent_runtime_begin_submission, worker, token},
        %{active_task: %{pid: worker}, active_token: token, submission_phase: :idle} = state
      ) do
    if expired?(state, state.correlation) do
      {:noreply, terminate_active_request(state, :request_timeout)}
    else
      send(worker, {:agent_runtime_submission_begun, token})
      {:noreply, %{state | submission_phase: :submitting}}
    end
  end

  def handle_info(
        {:agent_runtime_begin_submission, worker, token},
        %{active_task: %{pid: worker}, active_token: token, submission_phase: :submitting} = state
      ) do
    outcome =
      if state.termination_reason || expired?(state, state.correlation),
        do: :agent_runtime_submission_aborted,
        else: :agent_runtime_submission_begun

    send(worker, {outcome, token})
    {:noreply, state}
  end

  def handle_info(
        {:agent_runtime_commit, worker, token, %Conversation{} = conversation},
        %{active_task: %{pid: worker}, active_token: token} = state
      ) do
    state = apply_worker_commit(state, conversation)

    # A compaction whose base is no longer current is rejected for commit.
    # The worker keeps its compacted view for this round only; the next
    # request compacts again from authoritative history.
    state = %{state | submission_phase: :idle}

    case state.termination_reason do
      nil ->
        send(worker, {:agent_runtime_committed, token})
        {:noreply, state}

      reason ->
        {:noreply, terminate_active_request(state, reason)}
    end
  end

  def handle_info(
        {:agent_runtime_request_timeout, token},
        %{active_token: token, submission_phase: :submitting} = state
      ) do
    send(state.active_task.pid, :agent_runtime_abort_barrier)

    {:noreply,
     %{
       state
       | request_timer: nil,
         termination_reason: state.termination_reason || :request_timeout
     }}
  end

  def handle_info({:agent_runtime_request_timeout, token}, %{active_token: token} = state) do
    {:noreply, terminate_active_request(%{state | request_timer: nil}, :request_timeout)}
  end

  def handle_info({reference, run_result}, %{active_task: %{ref: reference}} = state) do
    Process.demonitor(reference, [:flush])

    result =
      if expired?(state, state.correlation), do: {:error, :request_timeout}, else: run_result

    {reply, event, state} = normalize_result(result, state.correlation, state)
    emit(state.configuration.event_destination, event)
    GenServer.reply(state.caller, reply)
    {:noreply, clear_request(state)}
  end

  def handle_info(
        {:DOWN, reference, :process, _pid, _reason},
        %{active_task: %{ref: reference}} = state
      ) do
    if is_nil(state.termination_reason) do
      result = Result.failed(:provider_unavailable, state.correlation)

      emit(
        state.configuration.event_destination,
        Event.new(:request_failed, state.correlation)
      )

      GenServer.reply(state.caller, {:ok, result})
      {:noreply, clear_request(state)}
    else
      {:noreply, complete_termination(state, state.termination_reason)}
    end
  end

  def handle_info(_message, state), do: {:noreply, state}

  defp start_request(state, request, caller, overrides) do
    correlation = request.correlation
    emit(state.configuration.event_destination, Event.new(:request_started, correlation))

    {task, token} =
      RequestWorker.start(state.configuration, state.conversation, request, overrides)

    timer =
      Process.send_after(
        self(),
        {:agent_runtime_request_timeout, token},
        remaining_timeout(state, correlation)
      )

    {:noreply,
     %{
       state
       | status: :busy,
         active_task: task,
         active_token: token,
         caller: caller,
         correlation: correlation,
         request_timer: timer,
         active_base_entries: state.conversation.entries
     }}
  end

  defp normalize_result(
         {:ok, output, %Conversation{} = conversation,
          %Vxpipe.AgentRuntime.PendingReplyReplay{} = pending},
         correlation,
         state
       ) do
    {reply, event, state} = normalize_result({:ok, output, conversation}, correlation, state)
    {reply, event, OutstandingOutputs.put_replay(state, correlation, pending)}
  end

  defp normalize_result({:ok, output, %Conversation{} = conversation}, correlation, state)
       when is_struct(output, Vxpipe.AgentRuntime.Dialogue) do
    result = Result.completed(output, correlation)

    {{:ok, result}, Event.new(:response_completed, correlation),
     apply_worker_commit(state, conversation)}
  end

  defp normalize_result({:error, reason}, correlation, state) when is_atom(reason) do
    result = Result.failed(reason, correlation)
    {{:ok, result}, Event.new(:request_failed, correlation), state}
  end

  defp normalize_result(_invalid, correlation, state) do
    result = Result.failed(:invalid_provider_response, correlation)
    {{:ok, result}, Event.new(:request_failed, correlation), state}
  end

  defp valid_assistant_message?(text) do
    String.valid?(text) and String.trim(text) != "" and
      byte_size(text) <= @maximum_recorded_assistant_bytes
  end

  defp valid_settled_message?(nil, _maximum), do: true

  defp valid_settled_message?(message, maximum), do: Message.valid_spoken?(message, maximum)

  defp admit_input(%{configuration: %{history_mode: :host_settled}} = state, request) do
    case OutstandingOutputs.open(state, request.correlation, nil) do
      {:ok, state} ->
        conversation =
          Conversation.append_exchange(
            state.conversation,
            [Message.user(request.input, request.origin)],
            request.correlation,
            :durable
          )

        %{state | conversation: conversation}

      {:error, :busy} ->
        state
    end
  end

  defp admit_input(state, _request), do: state

  defp admit_private_input(%{configuration: %{history_mode: :host_settled}} = state, request) do
    case OutstandingOutputs.open(state, request.correlation, nil) do
      {:ok, state} -> {:ok, state}
      {:error, :busy} -> {:error, :busy}
    end
  end

  defp admit_private_input(state, _request), do: {:ok, state}

  defp clear_request(state) do
    state = cancel_request_timer(state)

    %{
      state
      | status: :idle,
        active_task: nil,
        active_token: nil,
        caller: nil,
        correlation: nil,
        request_timer: nil,
        termination_reason: nil,
        submission_phase: :idle,
        cancel_callers: [],
        active_base_entries: nil
    }
  end

  defp remaining_timeout(state, correlation) do
    timeout = state.configuration.request_timeout_ms

    case admission_deadline(state, correlation) do
      nil -> timeout
      deadline -> max(0, min(deadline - System.monotonic_time(:millisecond), timeout))
    end
  end

  defp expired?(state, correlation) do
    deadline = admission_deadline(state, correlation)
    is_integer(deadline) and System.monotonic_time(:millisecond) >= deadline
  end

  defp admission_deadline(%{configuration: %{round_admission: nil}}, _correlation), do: nil
  defp admission_deadline(_, %{deadline_ms: deadline}) when is_integer(deadline), do: deadline
  defp admission_deadline(_, _), do: nil

  defp apply_worker_commit(state, worker) do
    conversation =
      Conversation.WorkerCommit.merge(state.conversation, state.active_base_entries, worker)

    %{state | conversation: conversation, active_base_entries: worker.entries}
  end

  defp terminate_active_request(state, reason) do
    _ = Task.shutdown(state.active_task, :brutal_kill)
    Process.demonitor(state.active_task.ref, [:flush])

    complete_termination(state, reason)
  end

  defp complete_termination(state, :cancelled) do
    result = Result.cancelled(state.correlation)
    emit_cancelled(state)
    GenServer.reply(state.caller, {:ok, result})
    reply_cancel_callers(state.cancel_callers)
    clear_request(state)
  end

  defp complete_termination(state, :request_timeout) do
    result = Result.failed(:request_timeout, state.correlation)

    emit(
      state.configuration.event_destination,
      Event.new(:request_failed, state.correlation)
    )

    GenServer.reply(state.caller, {:ok, result})
    reply_cancel_callers(state.cancel_callers)
    clear_request(state)
  end

  defp emit_cancelled(state) do
    emit(
      state.configuration.event_destination,
      Event.new(:request_cancelled, state.correlation)
    )
  end

  defp reply_cancel_callers(callers) do
    Enum.each(callers, &GenServer.reply(&1, :ok))
  end

  defp cancel_request_timer(%{request_timer: nil} = state), do: state

  defp cancel_request_timer(state) do
    _ = Process.cancel_timer(state.request_timer)
    %{state | request_timer: nil}
  end

  @doc false
  def observable?(:caller, true), do: true
  def observable?(_, _), do: false

  defp emit(destination, event), do: send(destination, {:agent_runtime_event, event})
end
