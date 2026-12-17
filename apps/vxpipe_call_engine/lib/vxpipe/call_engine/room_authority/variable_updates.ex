defmodule Vxpipe.CallEngine.RoomAuthority.VariableUpdates do
  @moduledoc "Orders external variable commits with transfer and room shutdown."
  alias Vxpipe.CallEngine.CallVariables
  alias Vxpipe.CallEngine.Command.PatchVariables
  alias Vxpipe.CallEngine.RoomAuthority.{Client, State}

  def track_caller(
        %{
          participant_transfer_runtime: %{
            plan: %{data_requests: owners},
            startup_options: options
          }
        },
        %{participant_id: participant, attachment: attachment},
        event,
        id
      )
      when map_size(owners) > 0 do
    :ok =
      CallVariables.caller_connection(
        Keyword.fetch!(options, :call_variables),
        participant,
        event,
        id,
        attachment
      )
  end

  def track_caller(_, _, _, _), do: :ok

  def submit(%{tenant_id: tenant, room_id: room} = auth, id, values) do
    command = PatchVariables.new(auth, id, values)
    GenServer.call(Client.via(tenant, room), command, 5_000)
  catch
    :exit, _ -> {:error, :unavailable}
  end

  def apply_patch(%PatchVariables{principal: auth} = command, state) do
    case admission(
           Map.get(auth, :incarnation_id) == state.snapshot.incarnation_id,
           state.startup_ready?
         ) do
      :ok -> commit(command, state)
      error -> {:reply, error, state}
    end
  end

  @doc false
  def admission(false, _), do: {:error, :expired}
  def admission(true, false), do: {:error, :unavailable}
  def admission(true, true), do: :ok

  defp commit(command, state) do
    with writer when is_pid(writer) <- CallVariables.whereis(state.snapshot.incarnation_id) do
      {recipients, activation} =
        case requester(state) do
          {key, id, activation} -> {%{key => id}, activation}
          nil -> {%{}, nil}
        end

      principal =
        Map.merge(command.principal, %{
          recipients: recipients,
          recipient_activation_id: activation
        })

      trusted = %{command | principal: principal}
      {:reply, CallVariables.patch(writer, trusted), state}
    else
      _ -> {:reply, {:error, :unavailable}, state}
    end
  catch
    :exit, _ -> {:reply, {:error, :unavailable}, state}
  end

  # The room owns the activation across coordinator restarts and native
  # input reallocation. Only a new invocation or dispatch needs a live PID.
  def requester(%{participant_transfer_runtime: %{plan: plan}, startup_ready?: true} = state) do
    with %{participant_id: id, activation_id: activation}
         when is_binary(activation) and activation != "" <- request_binding(state),
         true <- admitted?(state, id) do
      Enum.find_value(plan.participants, fn
        {key, %{kind: :agent, participant_id: ^id}} -> {key, id, activation}
        _ -> nil
      end)
    else
      _ -> nil
    end
  end

  def requester(_), do: nil

  def activation(state, %{participant_key: key, participant_id: id}) do
    case requester(state) do
      {^key, ^id, activation} -> activation
      _ -> nil
    end
  end

  def callable?(state, %{agent_participant_id: id, activation_id: activation}) do
    admitted?(state, id) and
      match?(
        {%{kind: :agent, participant_id: ^id}, ^activation, _},
        State.active_participant(state)
      )
  end

  defp admitted?(state, id) do
    admitted?(
      Map.get(state.participant_roles, id),
      MapSet.member?(state.participant_ids, id),
      MapSet.member?(state.committed_departures, id)
    )
  end

  @doc false
  def admitted?(:agent, true, false), do: true
  def admitted?(_, _, _), do: false

  # The incoming participant owns the binding after commit even while
  # the previous media capability is still being released.
  defp request_binding(%{
         pending_participant_transfer: %{handoff: %{stage: :releasing}} = pending
       }),
       do: pending.preparation.destination.participant

  defp request_binding(%{accepted_staff: staff}) when not is_nil(staff), do: nil
  defp request_binding(%{entry_run: entry}) when not is_nil(entry), do: nil
  defp request_binding(state), do: state.text_capability || state.speech_to_speech_runtime
end
