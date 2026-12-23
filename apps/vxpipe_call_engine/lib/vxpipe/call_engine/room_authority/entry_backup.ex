defmodule Vxpipe.CallEngine.RoomAuthority.EntryBackup do
  @moduledoc "One Entry alternate, gated by release of the original carrier leg."
  alias Vxpipe.CallEngine.{EntryHandoff, Id}
  alias Vxpipe.CallEngine.Flow.PhoneHandler
  alias Vxpipe.CallEngine.RoomAuthority.{ParticipantTransfer, StartupReadiness}
  alias Vxpipe.CallEngine.RoomAuthority.ParticipantTransfer.HumanHandoff

  def can_retry?(primary, released, current, terminal),
    do: primary and released and current and not terminal

  def authorized?(request, state) do
    plan = state.participant_transfer_runtime.plan

    case state.entry_run do
      %{backup: {:consumed, attempt}} ->
        request.trigger.reason == :primary_failed and request.trigger.attempt == attempt and
          request.destination_flow_key == PhoneHandler.backup(plan.phone_handler)

      %{backup: nil} ->
        request.trigger.reason in [:opening_completed, :key_wait_elapsed] and
          request.destination_flow_key == plan.entry_receiver

      _ ->
        false
    end
  end

  def released(
        token,
        owner,
        reason,
        %{
          pending_participant_transfer:
            %{request: %{trigger: %EntryHandoff{attempt: token}}} = pending
        } = state
      )
      when is_reference(token) do
    cond do
      is_nil(pending.preparation) ->
        {:noreply,
         put_in(
           state.pending_participant_transfer.early_release,
           Map.put_new(pending.early_release, owner, reason)
         )}

      owner(pending.preparation) == owner and is_pid(owner) ->
        state = put_in(state.entry_run.backup, {:released, token})
        HumanHandoff.failed(pending, failure(reason), state)

      true ->
        {:noreply, state}
    end
  end

  def released(
        token,
        owner,
        _,
        %{entry_run: %{backup: {:waiting, token, expected, request, timer}}} = state
      )
      when is_pid(expected) and expected == owner do
    Process.cancel_timer(timer)
    {:noreply, start(request, put_in(state.entry_run.backup, {:released, token}))}
  end

  def released(_, _, _, state), do: {:noreply, state}

  @doc false
  def failure(:rejected), do: :staff_rejected
  def failure(:busy), do: :staff_busy
  def failure(reason) when reason in [:no_answer, :timeout], do: :staff_unanswered
  def failure(:connection_failed), do: :staff_connection_failed
  def failure(_), do: :destination_connection_unavailable

  def elapsed(token, %{entry_run: %{backup: {:waiting, token, _, _, _}}} = state),
    do: {:noreply, stop(state)}

  def elapsed(_, state), do: {:noreply, state}

  def failed(
        %{request: %{trigger: %EntryHandoff{attempt: token, reason: reason}} = request} = pending,
        cause,
        state
      )
      when is_reference(token) and reason in [:opening_completed, :key_wait_elapsed] and
             cause in [
               :staff_not_dialed,
               :staff_busy,
               :staff_rejected,
               :staff_connection_failed,
               :staff_unanswered,
               :destination_connection_unavailable,
               :destination_media_unavailable,
               :deadline_elapsed
             ] do
    plan = state.participant_transfer_runtime.plan

    cond do
      not is_binary(PhoneHandler.backup(plan.phone_handler)) ->
        stop(state)

      cause == :staff_not_dialed and is_nil(pending.preparation) ->
        start(request, put_in(state.entry_run.backup, {:not_submitted, token}))

      not is_pid(owner(pending.preparation)) ->
        stop(state)

      state.entry_run.backup == {:released, token} ->
        start(request, state)

      true ->
        timer = Process.send_after(self(), {:entry_cleanup_elapsed, token}, 5000)

        put_in(
          state.entry_run.backup,
          {:waiting, token, owner(pending.preparation), request, timer}
        )
    end
  end

  def failed(_, _, state), do: stop(state)

  defp owner(%{outbound_leg: %{owner: pid, submission_status: :accepted}}), do: pid
  defp owner(_), do: nil

  def settled?({status, attempt}, attempt), do: status in [:released, :not_submitted]
  def settled?(_, _), do: false

  defp start(request, state) do
    plan = state.participant_transfer_runtime.plan
    connection = Map.get(state.connections, request.connection_id)

    current =
      match?(%{admission: :main}, connection) and connection.attachment == request.attachment

    primary = request.destination_flow_key == plan.entry_receiver
    released = settled?(state.entry_run.backup, request.trigger.attempt)
    terminal = state.startup_ready? or state.startup.status != :handing_off

    if can_retry?(primary, released, current, terminal),
      do: dial(request, state, plan),
      else: stop(state)
  end

  defp dial(request, state, plan) do
    target = Map.fetch!(plan.participants, PhoneHandler.backup(plan.phone_handler))
    attempt = make_ref()
    state = put_in(state.entry_run.backup, {:consumed, attempt})

    next = %{
      request
      | destination_generation: nil,
        destination_flow_key: target.flow_key,
        destination_participant_id: target.participant_id,
        command_id: Id.generate(:command),
        trigger: %{request.trigger | reason: :primary_failed, attempt: attempt}
    }

    case ParticipantTransfer.begin(next, nil, state) do
      {:noreply, state} -> state
      _ -> stop(state)
    end
  end

  defp stop(state) do
    StartupReadiness.failed(state, :entry_start_failed)
    if state.entry_run, do: put_in(state.entry_run.backup, :ended), else: state
  end
end
