defmodule Vxpipe.CallEngine.RoomAuthority.VariableUpdates do
  @moduledoc "Orders external variable commits with transfer and room shutdown."
  alias Vxpipe.CallEngine.CallVariables
  alias Vxpipe.CallEngine.Command.PatchVariables
  alias Vxpipe.CallEngine.RoomAuthority.Client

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
      {:reply, CallVariables.patch(writer, command), state}
    else
      _ -> {:reply, {:error, :unavailable}, state}
    end
  catch
    :exit, _ -> {:reply, {:error, :unavailable}, state}
  end
end
