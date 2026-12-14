defmodule Vxpipe.Gateway.Telephony.Leg do
  @moduledoc false

  use GenServer

  import Vxpipe.Gateway.Telephony.CallIngressBackend,
    only: [call_backend: 3, dispatch_start_event: 3]

  import Vxpipe.Gateway.Telephony.IncomingLegIdentity, only: [matching_event: 2, start_time: 2]

  alias Vxpipe.CallEngine.Room.Snapshot, as: RoomSnapshot
  alias Vxpipe.CallEngine.Telephony.Event
  alias Vxpipe.Calls.TelephonyAdmissionClaim

  alias Vxpipe.Gateway.Telephony.{
    CarrierCleanup,
    DirectOwner,
    CallerRecovery,
    CallerRecoveryJournal,
    ConfiguredService,
    EndCommandRetry,
    IncomingLegActivationResult,
    IncomingLegActivationContext,
    IncomingLegIdentity,
    IncomingSubmission,
    MediaAdmission,
    IngressIdentity,
    IngressRegistration,
    LegUsage
  }

  @spec start_link(keyword()) :: GenServer.on_start()
  def start_link(options) do
    service = Keyword.fetch!(options, :service)
    event = Keyword.fetch!(options, :event)
    GenServer.start_link(__MODULE__, options, name: IngressIdentity.via(service, event))
  end

  def child_spec(options) do
    service = Keyword.fetch!(options, :service)
    event = Keyword.fetch!(options, :event)

    %{
      id: {__MODULE__, IngressIdentity.key(service.identity, event)},
      start: {__MODULE__, :start_link, [options]},
      restart: :temporary
    }
  end

  @spec await(pid(), timeout()) :: :ok | {:ok, term()} | {:error, term()}
  def await(leg, timeout) when is_pid(leg) do
    GenServer.call(leg, :await, timeout)
  catch
    :exit, _reason -> {:error, :telephony_leg_unavailable}
  end

  def await(leg, %ConfiguredService{} = service, %Event{} = event, timeout) do
    GenServer.call(leg, {:await_incoming, service, event}, timeout)
  catch
    :exit, _reason -> {:error, :telephony_leg_unavailable}
  end

  @spec dispatch(pid(), Event.t(), timeout()) :: :ok | {:error, term()}
  def dispatch(leg, %Event{} = event, timeout) when is_pid(leg) do
    GenServer.call(leg, {:event, event}, timeout)
  catch
    :exit, _reason -> {:error, :telephony_leg_unavailable}
  end

  @doc false
  def dispatch_async(leg, %Event{} = event) when is_pid(leg),
    do: :gen_server.send_request(leg, {:event, event})

  @impl true
  def init(options) do
    service = Keyword.fetch!(options, :service)
    event = Keyword.fetch!(options, :event)

    {:ok, _keys} = IngressRegistration.register(service, event.provider_call_leg_id, :incoming)

    state = %{
      activation: nil,
      direct_owner: nil,
      recovery: nil,
      recovery_journal: nil,
      recovery_end_retry?: false,
      playback_worker: nil,
      playback_monitors: %{},
      caller_media: nil,
      caller_stream: nil,
      incoming_identity: nil,
      prepared: nil,
      answer_worker: nil,
      answer_result_received?: false,
      commands_drained?: true,
      retire?: false,
      end_worker: nil,
      end_requested?: false,
      end_retry?: false,
      end_accepted?: false,
      end_reason: nil,
      end_command_retry: %EndCommandRetry{},
      carrier_ended?: false,
      managed_cleanup?: false,
      cleanup: nil,
      token: make_ref(),
      backend: Keyword.fetch!(options, :backend),
      claim: nil,
      clock: Keyword.fetch!(options, :clock),
      identity: service.identity,
      service: service,
      initial_event: Keyword.fetch!(options, :event),
      incarnation_id: nil,
      room_monitor: nil,
      room_closed?: false,
      result: nil,
      status: :starting,
      usage: nil,
      waiters: []
    }

    {:ok, state, {:continue, :admit}}
  end

  @impl true
  def handle_continue(:admit, state) do
    {:noreply, admit(state)}
  end

  @impl true
  def handle_call({:event, _}, _, %{service: %{transport: :direct}, direct_owner: nil} = state),
    do: {:reply, {:error, :telephony_leg_mismatch}, state}

  def handle_call({:event, _}, {source, _}, %{direct_owner: {owner, _}} = state)
      when owner != source,
      do: {:reply, {:error, :telephony_leg_mismatch}, state}

  def handle_call({:event, %Event{kind: :recovery_playback_ended} = event}, _from, state) do
    with :ok <- matching_event(state.claim, event),
         %{id: id} when id == event.playback_id <- state.recovery do
      case CallerRecovery.playback_result(state, event.playback_outcome) do
        {:continue, state} -> {:reply, :ok, state}
        {:end, state} -> {:reply, :ok, close(state, state.recovery_journal.reason)}
      end
    else
      {:error, _} = error -> {:reply, error, state}
      _stale -> {:reply, :ok, state}
    end
  end

  def handle_call({:await_incoming, service, event}, from, state) do
    if state.service == service and matching_event(state.initial_event, event) == :ok do
      handle_call(:await, from, state)
    else
      {:reply, {:error, :telephony_leg_mismatch}, state}
    end
  end

  def handle_call(:await, _from, %{result: result} = state) when not is_nil(result) do
    {:reply, result, state}
  end

  def handle_call(:await, from, state) do
    {:noreply, %{state | waiters: [from | state.waiters]}}
  end

  def handle_call(
        {:event, %Event{kind: kind} = event},
        {source, _tag},
        %{status: :answering} = state
      )
      when kind in [:answered, :media_started] do
    with :ok <- matching_event(state.claim, event) do
      state = observe_usage(state, event)

      case project_started(state, event) do
        {:ok, state} ->
          case dispatch_start_event(state, source, event) do
            :ok -> {:reply, :ok, CallerRecovery.watch_media(state, event, source)}
            {:error, reason} -> {:reply, {:error, reason}, state}
          end

        {:error, reason, state} ->
          {:reply, {:error, reason}, close(state, reason)}
      end
    else
      {:error, reason} -> {:reply, {:error, reason}, state}
    end
  end

  def handle_call({:event, %Event{kind: kind} = event}, _from, %{status: :closing} = state)
      when kind in [:answered, :media_started] do
    case matching_event(state.claim, event) do
      :ok ->
        state =
          if state.carrier_ended?, do: state, else: state |> observe_usage(event) |> retry_end()

        {:reply, :ok, state}

      error ->
        {:reply, error, state}
    end
  end

  def handle_call({:event, %Event{kind: :answered} = event}, _from, %{status: :running} = state) do
    case matching_event(state.claim, event) do
      :ok -> {:reply, :ok, observe_usage(state, event)}
      {:error, reason} -> {:reply, {:error, reason}, state}
    end
  end

  def handle_call({:event, %Event{kind: :ended} = event}, {source, _tag}, state)
      when state.status in [:answering, :running, :closing, :failed] do
    with :ok <- matching_event(state.claim, event) do
      state =
        state
        |> CallerRecovery.abandon_transfer()
        |> CallerRecovery.journal(:carrier_ended)
        |> CallerRecovery.cancel()
        |> observe_usage(event)
        |> revoke_media()

      result =
        if state.activation do
          call_backend(state.backend, :handle_live_event, [
            state.claim,
            state.activation,
            source,
            event
          ])
        else
          if state.incarnation_id && not state.room_closed? do
            call_backend(state.backend, :cancel_incoming, [
              state.claim,
              state.token,
              :carrier_ended
            ])
          else
            :ok
          end
        end

      status = if result == :ok, do: :ended, else: :closing
      state = reply_waiters(terminal_end(%{state | status: status, carrier_ended?: true}), :ok)
      if status == :ended and is_nil(state.room_monitor), do: send(self(), :retire)
      {:reply, result, state}
    else
      {:error, reason} -> {:reply, {:error, reason}, state}
    end
  end

  def handle_call({:event, %Event{kind: :ended} = event}, _from, %{status: :ended} = state) do
    {:reply, matching_event(state.claim, event), state}
  end

  def handle_call({:event, event}, {source, _tag}, %{status: :running} = state) do
    case matching_event(state.claim, event) do
      :ok ->
        state = observe_usage(state, event)

        case call_backend(state.backend, :handle_live_event, [
               state.claim,
               state.activation,
               source,
               event
             ]) do
          :ok -> {:reply, :ok, CallerRecovery.watch_media(state, event, source)}
          {:error, reason} -> {:reply, {:error, reason}, state}
        end

      {:error, reason} ->
        {:reply, {:error, reason}, state}
    end
  end

  def handle_call({:event, _event}, _from, state) do
    {:reply, {:error, :telephony_leg_unavailable}, state}
  end

  @impl true
  def handle_info(message, state) do
    case CallerRecovery.handle_info(message, state) do
      {:continue, state} -> maybe_retire(state)
      {:end, state} -> maybe_retire(close(state, state.recovery_journal.reason))
      {:end, state, reason} -> maybe_retire(close(state, reason))
      :unhandled -> handle_leg_info(message, state)
    end
  end

  defp handle_leg_info(
         {:DOWN, monitor, :process, owner, _},
         %{direct_owner: {owner, monitor}, carrier_ended?: false} = state
       ) do
    binding = state.activation.binding
    Vxpipe.CallEngine.end_call(binding.tenant_id, binding.room_id, binding.incarnation_id)
    state = store_final(%{state | usage: LegUsage.fail(state.usage, :unknown)})
    # A missing peer cannot attest that the carrier ended. Leave the tracker unacknowledged.
    if state.cleanup do
      DirectOwner.cleanup_deadline()
      {:noreply, terminal_end(%{state | status: :failed, end_requested?: true})}
    else
      {:stop, :normal, state}
    end
  end

  defp handle_leg_info(
         {:direct_end_timeout, ref},
         %{direct_owner: {_, ref}, carrier_ended?: false} = state
       ),
       do: {:stop, :normal, store_final(%{state | usage: LegUsage.fail(state.usage, :unknown)})}

  defp handle_leg_info(:direct_cleanup_timeout, state), do: {:stop, :normal, state}

  defp handle_leg_info(:retire, state), do: maybe_retire(%{state | retire?: true})

  defp handle_leg_info(
         {:incoming_submission, :answer, worker, result},
         %{answer_worker: {worker, _monitor}} = state
       ) do
    state = answer_result(%{state | answer_result_received?: true}, result)
    maybe_retire(state)
  end

  defp handle_leg_info(
         {:incoming_submission, :end, worker, result},
         %{end_worker: {worker, _monitor}} = state
       ),
       do: {:noreply, %{state | end_accepted?: EndCommandRetry.accepted?(result)}}

  defp handle_leg_info(
         {:DOWN, monitor, :process, worker, reason},
         %{answer_worker: {worker, monitor}} = state
       ) do
    state = %{
      state
      | answer_worker: nil,
        commands_drained?: state.commands_drained? and reason == :normal
    }

    state =
      if state.answer_result_received?,
        do: state,
        else: answer_result(state, {:error, :submission_unknown})

    maybe_retire(state)
  end

  defp handle_leg_info(
         {:DOWN, monitor, :process, worker, reason},
         %{end_worker: {worker, monitor}} = state
       ) do
    state = %{
      state
      | end_worker: nil,
        commands_drained?: state.commands_drained? and reason == :normal
    }

    state =
      cond do
        not state.commands_drained? and state.recovery_journal != nil and
          not state.recovery_end_retry? and not state.carrier_ended? ->
          request_end(%{state | end_requested?: false})

        not state.commands_drained? or state.carrier_ended? ->
          terminal_end(state)

        state.end_retry? ->
          retry_end(%{state | end_retry?: false})

        not state.end_accepted? ->
          schedule_end(state)

        true ->
          state
      end

    maybe_retire(state)
  end

  defp handle_leg_info({:retry_carrier_end, token}, state) do
    state =
      case EndCommandRetry.take(state.end_command_retry, token) do
        {:ok, retry} -> request_end(%{state | end_command_retry: retry, end_requested?: false})
        :stale -> state
      end

    maybe_retire(state)
  end

  defp handle_leg_info(
         {:DOWN, monitor, :process, _room, reason},
         %{room_monitor: monitor, recovery: %{}} = state
       )
       when reason not in [
              {:shutdown, :api_hangup},
              {:shutdown, :remote_hangup},
              {:shutdown, :agent_hangup},
              {:shutdown, :no_key_pressed}
            ] do
    {:noreply, %{state | room_monitor: nil, room_closed?: true}}
  end

  defp handle_leg_info(
         {:DOWN, monitor, :process, _room, _reason},
         %{room_monitor: monitor} = state
       ) do
    state = %{state | room_monitor: nil, room_closed?: true}

    state =
      if state.carrier_ended?,
        do: %{state | status: :ended, retire?: true},
        else: close(state, :room_ended)

    maybe_retire(state)
  end

  defp handle_leg_info(message, %{cleanup: %CarrierCleanup{} = cleanup} = state) do
    case CarrierCleanup.handle_info(cleanup, message) do
      {:handled, cleanup} ->
        state = %{state | cleanup: cleanup}

        state =
          if CarrierCleanup.status(cleanup) == :unavailable,
            do: close(state, :cleanup_unavailable),
            else: state

        maybe_retire(state)

      :unhandled ->
        {:noreply, state}
    end
  end

  defp handle_leg_info(_message, state), do: {:noreply, state}

  defp maybe_retire(%{managed_cleanup?: true} = state) do
    state = store_final(state)

    ready? =
      CallerRecoveryJournal.settled?(state.recovery_journal) and state.carrier_ended? and
        state.room_closed? and state.commands_drained? and
        is_nil(state.answer_worker) and map_size(state.playback_monitors) == 0 and
        is_nil(state.end_worker) and
        not is_nil(state.cleanup) and
        CarrierCleanup.final_usage_stored?(state.cleanup, state.usage)

    if ready? do
      case CarrierCleanup.acknowledge(state.cleanup, state.usage, :carrier_ended, true) do
        {:ok, cleanup} -> {:stop, :normal, %{state | cleanup: cleanup}}
        {:error, :cleanup_unavailable, cleanup} -> {:stop, :normal, %{state | cleanup: cleanup}}
        {:error, _reason, cleanup} -> {:noreply, %{state | cleanup: cleanup}}
      end
    else
      {:noreply, state}
    end
  end

  # A lost observer cannot attest that its separate HTTP operation has drained.
  defp maybe_retire(%{commands_drained?: false} = state), do: {:noreply, state}

  defp maybe_retire(
         %{
           retire?: true,
           answer_worker: nil,
           playback_monitors: monitors,
           end_worker: nil,
           status: status
         } = state
       )
       when status in [:ended, :unclaimed, :replay] and map_size(monitors) == 0,
       do:
         if(CallerRecoveryJournal.settled?(state.recovery_journal),
           do: {:stop, :normal, state},
           else: {:noreply, state}
         )

  defp maybe_retire(state), do: {:noreply, state}

  defp admit(state) do
    case call_backend(state.backend, :claim_incoming, [state.identity, state.initial_event]) do
      {:ok, %TelephonyAdmissionClaim{} = claim} ->
        start_call(%{state | claim: claim})

      {:duplicate, %TelephonyAdmissionClaim{} = claim} ->
        # A replay cannot establish ownership of a prior admission's effects.
        Process.send_after(self(), :retire, 1_000)
        reply_waiters(%{state | claim: claim, status: :replay}, :ok)

      {:error, reason} ->
        unclaimed(state, reason)

      _invalid ->
        unclaimed(state, :invalid_telephony_call_backend_response)
    end
  end

  defp unclaimed(state, reason) do
    Process.send_after(self(), :retire, 1_000)
    reply_waiters(%{state | status: :unclaimed}, {:error, reason})
  end

  defp start_call(state) do
    case call_backend(state.backend, :start_incoming, [
           state.claim,
           state.service,
           self(),
           state.token
         ]) do
      {:ok, %RoomSnapshot{} = room, monitor} ->
        # Retain exact room ownership before persistence or answer preparation.
        claim = %{state.claim | call: %{state.claim.call | incarnation_id: room.incarnation_id}}

        identify_call(
          %{state | claim: claim, incarnation_id: room.incarnation_id, room_monitor: monitor},
          room
        )

      {:ok, %RoomSnapshot{} = room, monitor, :managed_cleanup} ->
        claim = %{state.claim | call: %{state.claim.call | incarnation_id: room.incarnation_id}}

        state = %{
          state
          | claim: claim,
            incarnation_id: room.incarnation_id,
            room_monitor: monitor,
            managed_cleanup?: true
        }

        bind_managed_call(state, room)

      {:error, _reason} ->
        _projection =
          call_backend(state.backend, :mark_incoming_failed, [state.claim, :room_start_failed])

        close(state, :room_start_failed)

      _invalid ->
        close(state, :invalid_telephony_call_backend_response)
    end
  end

  defp identify_call(state, room), do: identify_call(state, room, &bind_call(&1, room))

  defp identify_call(state, room, next) do
    case call_backend(state.backend, :identify_incoming, [
           state.service,
           state.claim,
           room,
           self()
         ]) do
      {:ok, %IncomingLegIdentity{} = identity} ->
        identity =
          if state.cleanup,
            do: %{
              identity
              | binding: %{identity.binding | cleanup_binding: state.cleanup.binding}
            },
            else: identity

        state = %{state | incoming_identity: identity, usage: identity.usage}

        if state.managed_cleanup? and is_nil(identity.usage),
          do: close(state, :usage_unavailable),
          else: next.(state)

      _failure ->
        close(state, :identity_preparation_failed)
    end
  end

  defp bind_managed_call(state, room) do
    {state, decision} =
      case call_backend(state.backend, :bind_incoming, [state.claim, room.incarnation_id]) do
        {:ok, decision, %TelephonyAdmissionClaim{} = claim, %CarrierCleanup{} = cleanup}
        when decision in [:admit, :cancel] ->
          {%{state | claim: claim, cleanup: cleanup}, decision}

        {:error, _reason, %TelephonyAdmissionClaim{} = claim, cleanup}
        when is_nil(cleanup) or is_struct(cleanup, CarrierCleanup) ->
          {%{state | claim: claim, cleanup: cleanup}, :error}

        _failure ->
          {state, :error}
      end

    identify_call(state, room, fn identified ->
      case decision do
        :admit -> prepare_call(identified)
        :cancel -> close(identified, :admission_cancelled)
        :error -> close(identified, :admission_failed)
      end
    end)
  end

  defp bind_call(state, room) do
    case call_backend(state.backend, :bind_incoming, [state.claim, room.incarnation_id]) do
      {:ok, :admit, %TelephonyAdmissionClaim{} = claim} ->
        prepare_call(%{state | claim: claim})

      {:ok, :cancel, %TelephonyAdmissionClaim{} = claim} ->
        close(%{state | claim: claim}, :admission_cancelled)

      _failure ->
        close(state, :admission_failed)
    end
  end

  defp prepare_call(state) do
    case call_backend(state.backend, :prepare_incoming, [state.incoming_identity]) do
      {:ok, prepared} ->
        activation = IncomingLegActivationResult.prepared(prepared)

        state = %{
          state
          | prepared: prepared,
            activation: activation,
            status: :answering
        }

        case IncomingSubmission.start(self(), :answer, fn ->
               call_backend(state.backend, :submit_incoming, [prepared])
             end) do
          {:ok, worker, monitor} -> %{state | answer_worker: {worker, monitor}}
          _failure -> close(state, :answer_submission_failed)
        end

      _failure ->
        close(state, :answer_preparation_failed)
    end
  end

  defp answer_result(%{carrier_ended?: true} = state, _result),
    do: reply_waiters(state, :ok)

  defp answer_result(
         %{service: %{transport: :direct}} = state,
         {:ok, %{submission: %{owner: owner, status: status}}}
       )
       when not is_pid(owner) or status != :accepted, do: close(state, :answer_submission_failed)

  defp answer_result(state, {:ok, activation}) do
    usage = IncomingLegActivationResult.identify_submission(state.usage, activation)
    state = %{state | usage: usage}

    if state.status in [:answering, :running] do
      state = %{state | activation: activation}

      if state.service.transport == :direct do
        owner = activation.submission.owner
        peer = DirectOwner.attach(owner, :incoming, activation.binding)
        reply_waiters(%{state | direct_owner: peer}, :ok)
      else
        reply_waiters(state, IncomingLegActivationResult.activation_result(activation))
      end
    else
      # An answer accepted after cancellation still belongs to this carrier leg.
      retry_end(reply_waiters(state, :ok))
    end
  end

  defp answer_result(%{status: :running} = state, _failure),
    do: reply_waiters(state, IncomingLegActivationResult.activation_result(state.activation))

  defp answer_result(%{status: :closing} = state, _failure),
    do: retry_end(reply_waiters(state, :ok))

  defp answer_result(state, _failure), do: close(state, :answer_submission_failed)

  defp project_started(state, event) do
    with {:ok, claim} <-
           call_backend(state.backend, :mark_incoming_started, [
             state.claim,
             state.incarnation_id,
             start_time(event, state.clock)
           ]),
         :ok <- call_backend(state.backend, :release_incoming, [claim, state.token]) do
      {:ok, %{state | claim: claim, status: :running}}
    else
      {:error, reason} -> {:error, reason, state}
      _invalid -> {:error, :invalid_telephony_call_backend_response, state}
    end
  end

  defp retry_end(%{commands_drained?: false} = state), do: terminal_end(state)
  defp retry_end(%{carrier_ended?: true} = state), do: terminal_end(state)

  defp retry_end(%{end_worker: worker} = state) when not is_nil(worker),
    do: %{state | end_retry?: true}

  defp retry_end(state),
    do: close(%{state | end_requested?: false}, state.end_reason || :admission_cancelled)

  defp close(%{status: :ended} = state, _reason), do: reply_waiters(state, :ok)

  defp close(state, reason) do
    state = state |> CallerRecovery.cancel() |> revoke_media()

    if state.incarnation_id do
      _cancel = call_backend(state.backend, :cancel_incoming, [state.claim, state.token, reason])
    end

    state = %{state | status: :closing, end_reason: state.end_reason || reason}
    state |> request_end() |> reply_waiters(:ok)
  end

  # During recovery the original owner may issue one same-ID end command after
  # losing a command observer. Drainage remains unknown for cleanup purposes.
  defp request_end(%{commands_drained?: false, recovery_journal: nil} = state),
    do: terminal_end(state)

  defp request_end(%{commands_drained?: false, recovery_end_retry?: true} = state),
    do: terminal_end(state)

  defp request_end(%{carrier_ended?: true} = state), do: terminal_end(state)
  defp request_end(%{end_worker: worker} = state) when not is_nil(worker), do: state
  defp request_end(%{end_requested?: true} = state), do: state

  defp request_end(%{direct_owner: {_, _} = peer} = state) do
    DirectOwner.request_end(peer, state.activation.binding, state.end_reason)
    %{state | end_requested?: true}
  end

  defp request_end(state) do
    state = CallerRecovery.journal(state, :hangup_requested)

    state = %{
      state
      | end_command_retry: EndCommandRetry.cancel(state.end_command_retry),
        recovery_end_retry?: not state.commands_drained?
    }

    case IncomingSubmission.start(self(), :end, fn ->
           call_backend(state.backend, :end_incoming, [
             state.service,
             state.initial_event,
             state.activation || state.incoming_identity,
             state.end_reason
           ])
         end) do
      {:ok, worker, monitor} ->
        %{state | end_worker: {worker, monitor}, end_requested?: true, end_accepted?: false}

      _failure ->
        schedule_end(state)
    end
  end

  defp schedule_end(state),
    do: %{
      state
      | end_requested?: true,
        end_command_retry: EndCommandRetry.schedule(state.end_command_retry)
    }

  defp terminal_end(state),
    do: %{
      state
      | end_command_retry: EndCommandRetry.cancel(state.end_command_retry),
        end_retry?: false
    }

  defp revoke_media(%{service: %{transport: :direct}} = state), do: state

  defp revoke_media(%{prepared: %IncomingLegActivationContext{} = prepared} = state) do
    MediaAdmission.revoke(prepared.media_admission, self())
    state
  end

  defp revoke_media(state), do: state

  defp reply_waiters(state, result) do
    Enum.each(state.waiters, &GenServer.reply(&1, result))
    %{state | result: result, waiters: []}
  end

  defp observe_usage(state, event) do
    store_final(%{state | usage: LegUsage.observe(state.usage, event)})
  end

  defp store_final(
         %{cleanup: %CarrierCleanup{}, usage: %LegUsage{attempt: %{terminal?: true}}} = state
       ) do
    case CarrierCleanup.begin_final(state.cleanup, state.usage) do
      {:ok, cleanup} -> %{state | cleanup: cleanup}
      {:error, _reason, cleanup} -> %{state | cleanup: cleanup}
    end
  end

  defp store_final(state), do: state
end
