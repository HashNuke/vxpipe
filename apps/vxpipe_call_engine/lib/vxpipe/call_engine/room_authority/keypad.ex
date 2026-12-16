defmodule Vxpipe.CallEngine.RoomAuthority.Keypad do
  @moduledoc false

  alias Vxpipe.CallEngine.{CallVariables, Id, KeypadPress, RoomAuthority}
  alias Vxpipe.CallEngine.Command.UpdateCallVariables
  alias Vxpipe.CallEngine.RoomAuthority.{CallerIdle, Entry, ParticipantTransfer}
  alias Vxpipe.CallEngine.RoomAuthority.Entry.Input, as: EntryInput
  alias Vxpipe.CallEngine.Tool.ParticipantTransfer.Request

  def handle(command, state) do
    active = RoomAuthority.active_participant(state)
    press = KeypadPress.new(command, pressed_by(command, state), active)
    opening_hold = EntryInput.opening_hold(state)
    menu_hold = EntryInput.menu_hold(state)

    cond do
      opening_hold != nil ->
        reply(opening_hold, press, state)

      transferring?(state) ->
        reply({:ignored, :transfer_in_progress}, press, state)

      menu_hold != nil ->
        reply(menu_hold, press, state)

      is_nil(active) ->
        reply({:ignored, :no_active_participant}, press, state)

      true ->
        match_action(press, active, state)
    end
  end

  defp transferring?(state) do
    state.pending_participant_transfer != nil or
      match?(%{action: {:transfer, _, _}}, state.action_announcement)
  end

  defp pressed_by(command, %{participant_transfer_runtime: %{plan: plan}}) do
    Enum.find_value(plan.participants, command.participant_id, fn {key, owner} ->
      if owner.participant_id == command.participant_id do
        if key == plan.entry_caller, do: :caller, else: key
      end
    end)
  end

  defp pressed_by(command, _), do: command.participant_id

  defp match_action(press, {owner, _, _} = active, state) do
    with true <- eligible_presser?(press, owner),
         %{} = action <-
           Enum.find(
             keypad_actions(owner),
             &(&1.key == press.key and &1.pressed_by == press.pressed_by)
           ) do
      apply_action(action, active, %{press | action: action}, state)
    else
      _ -> reply({:ignored, :no_matching_action}, press, state)
    end
  end

  defp eligible_presser?(%{pressed_by: :caller}, _owner), do: true

  defp eligible_presser?(%{source_participant_id: id}, %{
         kind: :human,
         participant_id: id,
         connection: %{mode: :dial}
       }),
       do: true

  defp eligible_presser?(_, _), do: false

  defp reply(outcome, press, state),
    do: {:reply, {:ok, outcome}, KeypadPress.record(press, outcome, state)}

  # Previously published participants may predate the keypad_actions field.
  defp keypad_actions(%{keypad_actions: actions}), do: actions
  defp keypad_actions(_participant), do: []

  defp apply_action(%{type: :variable} = action, {owner, activation, _}, press, state) do
    patch = Enum.reduce(Enum.reverse(action.path), true, fn key, nested -> %{key => nested} end)

    with {:ok, update} <-
           UpdateCallVariables.new(
             tenant_id: state.snapshot.tenant_id,
             room_id: state.snapshot.room_id,
             incarnation_id: state.snapshot.incarnation_id,
             participant_id: owner.participant_id,
             activation_id: activation,
             source_participant_id: press.source_participant_id,
             correlation_id: Id.generate(:turn),
             source: :dtmf,
             event_id: press.event_id,
             section: action.section,
             expected_revision: :current,
             operation: {:merge, patch},
             deadline: DateTime.add(DateTime.utc_now(), 1)
           ),
         {:ok, _} <-
           CallVariables.update(CallVariables.whereis(state.snapshot.incarnation_id), update) do
      reply(:applied, press, state)
    else
      {:error, error} -> reply({:failed, error.code}, press, state)
    end
  catch
    :exit, _ -> reply({:failed, :unavailable}, press, state)
  end

  defp apply_action(%{type: :transfer} = action, {owner, activation, capability}, press, state) do
    plan = state.participant_transfer_runtime.plan
    caller = Map.fetch!(plan.participants, plan.entry_caller)

    connection =
      Enum.find_value(state.connections, fn {id, connection} ->
        if connection.participant_id == caller.participant_id and connection.admission == :main,
          do: id
      end)

    with %{} = target <- Map.get(plan.participants, action.participant),
         true <- is_binary(connection) do
      request = %Request{
        tenant_id: state.snapshot.tenant_id,
        room_id: state.snapshot.room_id,
        incarnation_id: state.snapshot.incarnation_id,
        source_flow_key: owner.flow_key,
        source_participant_id: owner.participant_id,
        source_activation_id: activation,
        source_capability: capability,
        caller_participant_id: caller.participant_id,
        connection_id: connection,
        attachment:
          Vxpipe.CallEngine.DataRequest.Access.caller_attachment(
            state.connections,
            caller.participant_id
          ),
        command_id: Id.generate(:command),
        correlation_id: Id.generate(:turn),
        tool_call_id: nil,
        destination_flow_key: target.flow_key,
        destination_participant_id: target.participant_id,
        request_origin: :caller,
        reason: transfer_reason(press, owner),
        trigger: press
      }

      case ParticipantTransfer.begin(request, nil, state) do
        {:noreply, state} ->
          {:reply, {:ok, :started}, state |> Entry.transfer_started() |> CallerIdle.reconcile()}

        # History.failed already recorded this press when preparation could not start.
        {:reply, {:error, :unavailable}, state} ->
          {:reply, {:ok, {:failed, :unavailable}}, state}

        {:reply, {:error, reason}, state} ->
          reply({:failed, reason}, press, state)
      end
    else
      _ -> reply({:failed, :rejected}, press, state)
    end
  end

  defp transfer_reason(%{pressed_by: :caller, key: key}, _owner), do: "The caller pressed #{key}."

  defp transfer_reason(%{key: key}, owner), do: "#{owner.name || owner.flow_key} pressed #{key}."
end
