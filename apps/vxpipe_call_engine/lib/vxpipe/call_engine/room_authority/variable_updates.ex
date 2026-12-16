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
      principal =
        Map.merge(command.principal, %{
          recipients: recipients(state),
          recipient_activation_id: activation(state)
        })

      trusted = %{command | principal: principal}
      {:reply, CallVariables.patch(writer, trusted), state}
    else
      _ -> {:reply, {:error, :unavailable}, state}
    end
  catch
    :exit, _ -> {:reply, {:error, :unavailable}, state}
  end

  # Capability replacement can lag the handoff commit while media is releasing.
  def recipients(%{participant_transfer_runtime: %{plan: plan}} = state) do
    id = admitted_binding(state)

    for {key, %{kind: :agent, participant_id: ^id}} <- plan.participants,
        Map.get(state.participant_roles, id) == :agent,
        MapSet.member?(state.participant_ids, id),
        not MapSet.member?(state.committed_departures, id),
        into: %{},
        do: {key, id}
  end

  def recipients(_), do: %{}

  def activation(%{
        pending_participant_transfer: %{
          handoff: %{stage: :releasing},
          preparation: %{destination: %{participant: participant}}
        }
      }),
      do: participant.activation_id

  def activation(state) do
    case State.active_participant(state) do
      {%{kind: :agent}, activation, _} -> activation
      _ -> nil
    end
  end

  defp admitted_binding(%{
         pending_participant_transfer: %{handoff: %{stage: :releasing}, request: request}
       }),
       do: request.destination_participant_id

  defp admitted_binding(state) do
    case State.active_participant(state) do
      {%{kind: :agent, participant_id: id}, _, _} -> id
      _ -> nil
    end
  end
end
